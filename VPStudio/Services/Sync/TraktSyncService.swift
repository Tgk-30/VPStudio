import CryptoKit
import Foundation
import Security

// MARK: - Bundled Trakt App Credentials

/// Default Trakt OAuth app credentials bundled with VPStudio.
/// Users can override these in Settings > Trakt > Advanced.
enum TraktDefaults {
    static let clientId = "TRAKT_CLIENT_ID_PLACEHOLDER"
    static let clientSecret = "TRAKT_CLIENT_SECRET_PLACEHOLDER"

    /// Returns effective credentials: user-override if non-empty, otherwise bundled defaults.
    static func resolvedCredentials(
        userClientId: String?,
        userClientSecret: String?
    ) -> (clientId: String, clientSecret: String)? {
        let id = userClientId?.trimmingCharacters(in: .whitespacesAndNewlines) ?? clientId
        let secret = userClientSecret?.trimmingCharacters(in: .whitespacesAndNewlines) ?? clientSecret

        guard !id.isEmpty, id != "TRAKT_CLIENT_ID_PLACEHOLDER",
              !secret.isEmpty, secret != "TRAKT_CLIENT_SECRET_PLACEHOLDER"
        else { return nil }
        return (id, secret)
    }

    static var hasBundledCredentials: Bool {
        clientId != "TRAKT_CLIENT_ID_PLACEHOLDER" && clientSecret != "TRAKT_CLIENT_SECRET_PLACEHOLDER"
    }
}

enum TraktVerificationURLPolicy {
    nonisolated static let activationURL = URL(string: "https://trakt.tv/activate")!

    nonisolated static func trustedURL(from value: String) -> URL? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let components = URLComponents(string: trimmed),
              components.scheme?.lowercased() == "https",
              components.host?.lowercased() == "trakt.tv",
              components.port == nil,
              components.user == nil,
              components.password == nil,
              components.query == nil,
              components.fragment == nil,
              components.percentEncodedPath == "/activate"
                || components.percentEncodedPath == "/activate/" else {
            return nil
        }
        return activationURL
    }
}

/// Trakt.tv sync service for watchlist, history, and scrobbling
actor TraktSyncService {
    private static let authorizationRedirectURI = "urn:ietf:wg:oauth:2.0:oob"
    nonisolated static let customListPageSize = 50
    nonisolated static let maximumCustomListPages = 200
    private static let defaultSession: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        _ = configuration.gated(.sync)
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 90
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        return URLSession(configuration: configuration)
    }()

    private let clientId: String
    private let clientSecret: String
    private let baseURL = "https://api.trakt.tv"
    private let session: URLSession
    private var accessToken: String?
    private var refreshToken: String?
    /// Advances whenever bearer authority is replaced or revoked. In-flight
    /// refreshes and retry paths must still match this generation before they
    /// can restore tokens or issue a second authenticated request.
    private var sessionGeneration: UInt64 = 0
    private let onTokensRefreshed: (@Sendable (String, String?) async -> Void)?

    init(
        clientId: String,
        clientSecret: String,
        session: URLSession? = nil,
        onTokensRefreshed: (@Sendable (String, String?) async -> Void)? = nil
    ) {
        self.clientId = clientId
        self.clientSecret = clientSecret
        self.session = session ?? Self.defaultSession
        self.onTokensRefreshed = onTokensRefreshed
    }

    // MARK: - OAuth (legacy code exchange)

    func getAuthorizationURL() -> URL? {
        let authorizationSession = beginAuthorizationSession()
        var components = URLComponents(string: "https://trakt.tv/oauth/authorize")
        components?.queryItems = [
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "client_id", value: self.clientId),
            URLQueryItem(name: "redirect_uri", value: Self.authorizationRedirectURI),
            URLQueryItem(name: "state", value: authorizationSession.state),
            URLQueryItem(name: "code_challenge", value: authorizationSession.codeChallenge),
            URLQueryItem(name: "code_challenge_method", value: authorizationSession.codeChallengeMethod),
        ]
        return components?.url
    }

    func exchangeCode(_ code: String, returnedState: String? = nil) async throws {
        let trimmedCode = code.trimmingCharacters(in: .whitespacesAndNewlines)
        let authorizationSession = try validateAuthorizationSession(returnedState: returnedState)
        let body: [String: String] = [
            "code": trimmedCode,
            "client_id": self.clientId,
            "client_secret": self.clientSecret,
            "redirect_uri": Self.authorizationRedirectURI,
            "grant_type": "authorization_code",
            "code_verifier": authorizationSession.codeVerifier,
        ]

        let response: TokenResponse = try await post(path: "/oauth/token", body: body, auth: false)
        accessToken = response.accessToken
        refreshToken = response.refreshToken
        clearAuthorizationSession()
        await onTokensRefreshed?(response.accessToken, response.refreshToken)
    }

    // MARK: - OAuth (device code flow)

    /// Requests a device code from Trakt. The user visits the verification URL
    /// and enters the user code to authorize the app.
    func requestDeviceCode() async throws -> DeviceCodeResponse {
        let body: [String: String] = ["client_id": self.clientId]
        let response: DeviceCodeResponse = try await post(
            path: "/oauth/device/code",
            body: body,
            auth: false
        )
        guard TraktVerificationURLPolicy.trustedURL(from: response.verificationUrl) != nil else {
            throw TraktError.untrustedVerificationURL
        }
        return response
    }

    /// Polls Trakt for token exchange after the user has entered the device code.
    /// Returns `.pending` while waiting, `.success` when authorized, or throws on expiry/denial.
    func pollDeviceToken(deviceCode: String) async throws -> DevicePollResult {
        let body: [String: String] = [
            "code": deviceCode,
            "client_id": self.clientId,
            "client_secret": self.clientSecret,
        ]

        guard let url = URL(string: self.baseURL + "/oauth/device/token") else {
            throw TraktError.invalidURL
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        Self.prepareSensitiveRequest(&request)

        let (data, response) = try await BoundedHTTPResponseLoader.data(
            for: request,
            session: session,
            redirectPolicy: .sameOrigin,
            isolatesSensitiveRequest: true,
            maximumBytes: HTTPResponseBudget.syncProvider
        )
        guard let http = response as? HTTPURLResponse else {
            throw TraktError.httpError(0)
        }

        switch http.statusCode {
        case 200:
            let decoder = JSONDecoder()
            decoder.keyDecodingStrategy = .convertFromSnakeCase
            let tokenResponse = try decoder.decode(TokenResponse.self, from: data)
            accessToken = tokenResponse.accessToken
            refreshToken = tokenResponse.refreshToken
            await onTokensRefreshed?(tokenResponse.accessToken, tokenResponse.refreshToken)
            return .success(access: tokenResponse.accessToken, refresh: tokenResponse.refreshToken)
        case 400:
            return .pending
        case 404:
            throw TraktError.deviceCodeInvalid
        case 409:
            throw TraktError.deviceCodeAlreadyUsed
        case 410:
            throw TraktError.deviceCodeExpired
        case 418:
            throw TraktError.deviceCodeDenied
        case 429:
            return .slowDown
        default:
            throw TraktError.httpError(http.statusCode)
        }
    }

    func setTokens(access: String, refresh: String?) {
        sessionGeneration &+= 1
        accessToken = access
        refreshToken = refresh
    }

    func invalidateSession() {
        sessionGeneration &+= 1
        accessToken = nil
        refreshToken = nil
        clearAuthorizationSession()
    }

    func currentTokens() -> (access: String?, refresh: String?) {
        (accessToken, refreshToken)
    }

    private func refreshAccessToken(expectedGeneration: UInt64) async throws {
        guard expectedGeneration == sessionGeneration else {
            throw TraktError.notConnected
        }
        guard let refreshToken, !refreshToken.isEmpty else {
            throw TraktError.unauthorized
        }

        let body: [String: String] = [
            "refresh_token": refreshToken,
            "client_id": self.clientId,
            "client_secret": self.clientSecret,
            "redirect_uri": Self.authorizationRedirectURI,
            "grant_type": "refresh_token",
        ]

        let response: TokenResponse = try await performPost(path: "/oauth/token", body: body, token: nil)
        guard expectedGeneration == sessionGeneration else {
            throw TraktError.notConnected
        }
        accessToken = response.accessToken
        if let newRefresh = response.refreshToken, !newRefresh.isEmpty {
            self.refreshToken = newRefresh
        }
        await onTokensRefreshed?(response.accessToken, self.refreshToken)
    }

    // MARK: - Sync

    func getWatchlist(type: MediaType, page: Int = 1) async throws -> [TraktItem] {
        let resourcePath = "/sync/watchlist/\(type == .movie ? "movies" : "shows")"
        return try await pagedGet(resourcePath: resourcePath, page: page)
    }

    func getHistory(type: MediaType, page: Int = 1) async throws -> [TraktHistoryItem] {
        let resourcePath = "/sync/history/\(type == .movie ? "movies" : "shows")"
        return try await pagedGet(resourcePath: resourcePath, page: page)
    }

    func getRatings(type: MediaType, page: Int = 1) async throws -> [TraktRatingItem] {
        let resourcePath = "/sync/ratings/\(type == .movie ? "movies" : "shows")"
        return try await pagedGet(resourcePath: resourcePath, page: page)
    }

    func getWatched(type: MediaType) async throws -> [TraktWatchedItem] {
        let path = "/sync/watched/\(type == .movie ? "movies" : "shows")"
        return try await get(path: path)
    }

    private func pagedGet<T: Decodable>(resourcePath: String, page: Int) async throws -> T {
        let path = "\(resourcePath)?page=\(page)&limit=50"
        do {
            return try await get(path: path)
        } catch let error as TraktError {
            if case .httpError = error, page == 1 {
                // Compatibility fallback for stubs/servers that only expose the base path.
                return try await get(path: resourcePath)
            }
            throw error
        }
    }

    // MARK: - Add/Remove

    func addToWatchlist(imdbId: String, type: MediaType) async throws {
        let ids = try Self.traktMediaIds(from: imdbId)
        let body: [String: Any] = [
            type == .movie ? "movies" : "shows": [
                ["ids": ids]
            ]
        ]
        let _: TraktSyncResponse = try await post(path: "/sync/watchlist", body: body, auth: true)
    }

    func removeFromWatchlist(imdbId: String, type: MediaType) async throws {
        let ids = try Self.traktMediaIds(from: imdbId)
        let body: [String: Any] = [
            type == .movie ? "movies" : "shows": [
                ["ids": ids]
            ]
        ]
        let _: TraktSyncResponse = try await post(path: "/sync/watchlist/remove", body: body, auth: true)
    }

    func addRating(imdbId: String, rating: Int, type: MediaType) async throws {
        let ids = try Self.traktMediaIds(from: imdbId)
        let body: [String: Any] = [
            type == .movie ? "movies" : "shows": [
                ["ids": ids, "rating": rating]
            ]
        ]
        let _: TraktSyncResponse = try await post(path: "/sync/ratings", body: body, auth: true)
    }

    func removeRating(imdbId: String, type: MediaType) async throws {
        let ids = try Self.traktMediaIds(from: imdbId)
        let body: [String: Any] = [
            type == .movie ? "movies" : "shows": [
                ["ids": ids]
            ]
        ]
        let _: TraktSyncResponse = try await post(path: "/sync/ratings/remove", body: body, auth: true)
    }

    func addToHistory(
        imdbId: String,
        type: MediaType,
        episodeId: String? = nil,
        watchedAt: Date = Date()
    ) async throws {
        let formatter = ISO8601DateFormatter()
        let watchedAtString = formatter.string(from: watchedAt)
        let ids = try Self.traktMediaIds(from: imdbId)

        let body: [String: Any]
        if type == .series,
           let episodeId,
           !episodeId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            if let episodeIds = Self.traktEpisodeIds(from: episodeId) {
                body = [
                    "episodes": [
                        ["ids": episodeIds, "watched_at": watchedAtString]
                    ]
                ]
            } else if let episodeContext = TraktEpisodeIdentifierPolicy.seasonEpisode(from: episodeId) {
                body = [
                    "shows": [
                        [
                            "ids": ids,
                            "seasons": [
                                [
                                    "number": episodeContext.season,
                                    "episodes": [
                                        [
                                            "number": episodeContext.episode,
                                            "watched_at": watchedAtString,
                                        ]
                                    ],
                                ]
                            ],
                        ]
                    ]
                ]
            } else {
                throw TraktError.invalidIdentifier("Invalid Trakt episode ID.")
            }
        } else {
            body = [
                type == .movie ? "movies" : "shows": [
                    ["ids": ids, "watched_at": watchedAtString]
                ]
            ]
        }

        let _: TraktSyncResponse = try await post(path: "/sync/history", body: body, auth: true)
    }

    private static func traktMediaIds(from mediaId: String) throws -> [String: Any] {
        if let normalizedIMDbID = IMDbIdentifierPolicy.appScopedID(in: mediaId) {
            return ["imdb": normalizedIMDbID]
        }

        if let tmdbID = MetadataProviderIdentifierPolicy.tmdbID(from: mediaId) {
            return ["tmdb": tmdbID]
        }

        throw TraktError.invalidIdentifier("Invalid IMDb, OMDb, or TMDb ID.")
    }
}

enum TraktEpisodeIdentifierPolicy {
    static func canonicalID(from episodeId: String?) -> String? {
        guard let episodeId = episodeId?.trimmingCharacters(in: .whitespacesAndNewlines),
              !episodeId.isEmpty else {
            return nil
        }
        if let imdbID = IMDbIdentifierPolicy.episodeScopedID(in: episodeId) {
            return imdbID
        }
        if let context = seasonEpisode(from: episodeId) {
            return String(format: "s%02de%02d", context.season, context.episode)
        }
        return nil
    }

    static func seasonEpisode(from episodeId: String?) -> (season: Int, episode: Int)? {
        guard let episodeId else { return nil }
        guard let match = episodeId.range(
            of: #"s[0-9]{1,3}e\#(EpisodePlaybackCoordinate.episodeDigits)"#,
            options: [.regularExpression, .caseInsensitive]
        ) else {
            return nil
        }

        let token = episodeId[match].lowercased()
        let parts = token
            .replacingOccurrences(of: "s", with: "")
            .split(separator: "e", maxSplits: 1)

        guard parts.count == 2,
              let season = Int(parts[0]),
              let episode = Int(parts[1]) else {
            return nil
        }

        return (season, episode)
    }

    static func canSyncEpisodeID(_ episodeId: String?) -> Bool {
        guard let episodeId = episodeId?.trimmingCharacters(in: .whitespacesAndNewlines),
              !episodeId.isEmpty else {
            return true
        }
        return canonicalID(from: episodeId) != nil
    }
}

extension TraktSyncService {
    // MARK: - Custom Lists

    func getCustomLists() async throws -> [TraktCustomList] {
        try await get(path: "/users/me/lists")
    }

    func getListItems(listId: Int) async throws -> [TraktListItem] {
        let resourcePath = "/users/me/lists/\(listId)/items"
        var items: [TraktListItem] = []
        items.reserveCapacity(Self.customListPageSize)

        for page in 1...Self.maximumCustomListPages {
            try Task.checkCancellation()
            let pageItems: [TraktListItem] = try await get(
                path: "\(resourcePath)?page=\(page)&limit=\(Self.customListPageSize)"
            )
            items.append(contentsOf: pageItems)
            if pageItems.count < Self.customListPageSize {
                return items
            }
        }

        // Never hand a known-partial list to the reconciliation layer: callers
        // remove local/remote entries that are absent from this result.
        throw TraktError.paginationLimitExceeded
    }

    func createCustomList(name: String, description: String? = nil) async throws -> TraktCustomList {
        var body: [String: Any] = ["name": name, "privacy": "private"]
        if let description { body["description"] = description }
        return try await post(path: "/users/me/lists", body: body, auth: true)
    }

    func addToCustomList(listId: Int, imdbIds: [(id: String, type: MediaType)]) async throws {
        var movies: [[String: Any]] = []
        var shows: [[String: Any]] = []
        for item in imdbIds {
            let entry: [String: Any] = ["ids": try Self.traktMediaIds(from: item.id)]
            if item.type == .movie { movies.append(entry) } else { shows.append(entry) }
        }
        var body: [String: Any] = [:]
        if !movies.isEmpty { body["movies"] = movies }
        if !shows.isEmpty { body["shows"] = shows }
        let _: TraktSyncResponse = try await post(path: "/users/me/lists/\(listId)/items", body: body, auth: true)
    }

    func removeFromCustomList(listId: Int, imdbIds: [(id: String, type: MediaType)]) async throws {
        var movies: [[String: Any]] = []
        var shows: [[String: Any]] = []
        for item in imdbIds {
            let entry: [String: Any] = ["ids": try Self.traktMediaIds(from: item.id)]
            if item.type == .movie { movies.append(entry) } else { shows.append(entry) }
        }
        var body: [String: Any] = [:]
        if !movies.isEmpty { body["movies"] = movies }
        if !shows.isEmpty { body["shows"] = shows }
        let _: TraktSyncResponse = try await post(path: "/users/me/lists/\(listId)/items/remove", body: body, auth: true)
    }

    func deleteCustomList(listId: Int) async throws {
        try await delete(path: "/users/me/lists/\(listId)")
    }

    // MARK: - Scrobbling

    func startScrobble(imdbId: String, type: MediaType, progress: Double, episodeId: String? = nil) async throws {
        let body = try scrobbleBody(imdbId: imdbId, type: type, progress: progress, episodeId: episodeId)
        let _: ScrobbleResponse = try await post(path: "/scrobble/start", body: body, auth: true)
    }

    func pauseScrobble(imdbId: String, type: MediaType, progress: Double, episodeId: String? = nil) async throws {
        let body = try scrobbleBody(imdbId: imdbId, type: type, progress: progress, episodeId: episodeId)
        let _: ScrobbleResponse = try await post(path: "/scrobble/pause", body: body, auth: true)
    }

    func stopScrobble(imdbId: String, type: MediaType, progress: Double, episodeId: String? = nil) async throws {
        let body = try scrobbleBody(imdbId: imdbId, type: type, progress: progress, episodeId: episodeId)
        let _: ScrobbleResponse = try await post(path: "/scrobble/stop", body: body, auth: true)
    }

    private func scrobbleBody(
        imdbId: String,
        type: MediaType,
        progress: Double,
        episodeId: String?
    ) throws -> [String: Any] {
        let ids = try Self.traktMediaIds(from: imdbId)
        if type == .series,
           let episodeIds = Self.traktEpisodeIds(from: episodeId) {
            return [
                "episode": ["ids": episodeIds],
                "progress": progress,
            ]
        }
        if type == .series,
           let episodeContext = TraktEpisodeIdentifierPolicy.seasonEpisode(from: episodeId) {
            return [
                "show": ["ids": ids],
                "episode": [
                    "season": episodeContext.season,
                    "number": episodeContext.episode,
                ],
                "progress": progress,
            ]
        }

        let rootKey = type == .movie ? "movie" : "show"
        return [
            rootKey: ["ids": ids],
            "progress": progress,
        ]
    }

    private static func traktEpisodeIds(from episodeId: String?) -> [String: Any]? {
        guard let trimmed = episodeId?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return nil
        }

        if let normalizedIMDbID = IMDbIdentifierPolicy.episodeScopedID(in: trimmed) {
            return ["imdb": normalizedIMDbID]
        }

        // "tmdb-episode-N" is an app-generated placeholder minted when the
        // provider lacks a real episode identity; it is not a Trakt-known TMDB
        // episode id, so never sync it as one.
        if trimmed.lowercased().hasPrefix("tmdb-episode-") {
            return nil
        }

        if let tmdbID = MetadataProviderIdentifierPolicy.tmdbID(from: trimmed) {
            return ["tmdb": tmdbID]
        }

        return nil
    }

    // MARK: - Networking

    private func get<T: Decodable>(path: String) async throws -> T {
        let expectedGeneration = sessionGeneration
        guard let token = accessToken, !token.isEmpty else {
            throw TraktError.notConnected
        }
        if isExplicitlyExpiredPlaceholder(token) && (refreshToken?.isEmpty != false) {
            throw TraktError.unauthorized
        }
        if shouldPreemptivelyRefresh(accessToken: token) {
            try await refreshAccessToken(expectedGeneration: expectedGeneration)
            guard expectedGeneration == sessionGeneration else { throw TraktError.notConnected }
            guard let refreshedToken = accessToken, !refreshedToken.isEmpty else {
                throw TraktError.unauthorized
            }
            let result: T = try await performGet(path: path, token: refreshedToken)
            guard expectedGeneration == sessionGeneration else { throw TraktError.notConnected }
            return result
        }

        do {
            let result: T = try await performGet(path: path, token: token)
            guard expectedGeneration == sessionGeneration else { throw TraktError.notConnected }
            return result
        } catch TraktError.unauthorized {
            guard expectedGeneration == sessionGeneration else { throw TraktError.notConnected }
            try await refreshAccessToken(expectedGeneration: expectedGeneration)
            guard expectedGeneration == sessionGeneration else { throw TraktError.notConnected }
            guard let refreshedToken = accessToken, !refreshedToken.isEmpty else {
                throw TraktError.unauthorized
            }
            let result: T = try await performGet(path: path, token: refreshedToken)
            guard expectedGeneration == sessionGeneration else { throw TraktError.notConnected }
            return result
        }
    }

    private func performGet<T: Decodable>(path: String, token: String) async throws -> T {
        guard let url = URL(string: baseURL + path) else { throw TraktError.invalidURL }
        var request = URLRequest(url: url)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("2", forHTTPHeaderField: "trakt-api-version")
        request.setValue(self.clientId, forHTTPHeaderField: "trakt-api-key")
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        Self.prepareSensitiveRequest(&request)

        let (data, response) = try await BoundedHTTPResponseLoader.data(
            for: request,
            session: session,
            redirectPolicy: .sameOrigin,
            isolatesSensitiveRequest: true,
            maximumBytes: HTTPResponseBudget.syncProvider
        )
        guard let http = response as? HTTPURLResponse else {
            throw TraktError.httpError(0)
        }

        switch http.statusCode {
        case 200...299:
            break
        case 401:
            throw TraktError.unauthorized
        default:
            throw TraktError.httpError(http.statusCode)
        }

        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(T.self, from: data)
    }

    private func post<T: Decodable>(path: String, body: Any, auth: Bool) async throws -> T {
        if !auth {
            return try await performPost(path: path, body: body, token: nil)
        }

        let expectedGeneration = sessionGeneration
        guard let token = accessToken, !token.isEmpty else {
            throw TraktError.notConnected
        }
        if isExplicitlyExpiredPlaceholder(token) && (refreshToken?.isEmpty != false) {
            throw TraktError.unauthorized
        }
        if shouldPreemptivelyRefresh(accessToken: token) {
            try await refreshAccessToken(expectedGeneration: expectedGeneration)
            guard expectedGeneration == sessionGeneration else { throw TraktError.notConnected }
            guard let refreshedToken = accessToken, !refreshedToken.isEmpty else {
                throw TraktError.unauthorized
            }
            let result: T = try await performPost(path: path, body: body, token: refreshedToken)
            guard expectedGeneration == sessionGeneration else { throw TraktError.notConnected }
            return result
        }

        do {
            let result: T = try await performPost(path: path, body: body, token: token)
            guard expectedGeneration == sessionGeneration else { throw TraktError.notConnected }
            return result
        } catch TraktError.unauthorized {
            guard expectedGeneration == sessionGeneration else { throw TraktError.notConnected }
            try await refreshAccessToken(expectedGeneration: expectedGeneration)
            guard expectedGeneration == sessionGeneration else { throw TraktError.notConnected }
            guard let refreshedToken = accessToken, !refreshedToken.isEmpty else {
                throw TraktError.unauthorized
            }
            let result: T = try await performPost(path: path, body: body, token: refreshedToken)
            guard expectedGeneration == sessionGeneration else { throw TraktError.notConnected }
            return result
        }
    }

    private func performPost<T: Decodable>(path: String, body: Any, token: String?) async throws -> T {
        guard let url = URL(string: baseURL + path) else { throw TraktError.invalidURL }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("2", forHTTPHeaderField: "trakt-api-version")
        request.setValue(self.clientId, forHTTPHeaderField: "trakt-api-key")
        if let token, !token.isEmpty {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        Self.prepareSensitiveRequest(&request)

        let (data, response) = try await BoundedHTTPResponseLoader.data(
            for: request,
            session: session,
            redirectPolicy: .sameOrigin,
            isolatesSensitiveRequest: true,
            maximumBytes: HTTPResponseBudget.syncProvider
        )
        guard let http = response as? HTTPURLResponse else {
            throw TraktError.httpError(0)
        }

        switch http.statusCode {
        case 200...299:
            break
        case 401:
            throw TraktError.unauthorized
        default:
            throw TraktError.httpError(http.statusCode)
        }

        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(T.self, from: data)
    }

    private func delete(path: String) async throws {
        let expectedGeneration = sessionGeneration
        guard let token = accessToken, !token.isEmpty else {
            throw TraktError.notConnected
        }
        if isExplicitlyExpiredPlaceholder(token) && (refreshToken?.isEmpty != false) {
            throw TraktError.unauthorized
        }
        if shouldPreemptivelyRefresh(accessToken: token) {
            try await refreshAccessToken(expectedGeneration: expectedGeneration)
            guard expectedGeneration == sessionGeneration else { throw TraktError.notConnected }
            guard let refreshedToken = accessToken, !refreshedToken.isEmpty else {
                throw TraktError.unauthorized
            }
            try await performDelete(path: path, token: refreshedToken)
            guard expectedGeneration == sessionGeneration else { throw TraktError.notConnected }
            return
        }

        do {
            try await performDelete(path: path, token: token)
            guard expectedGeneration == sessionGeneration else { throw TraktError.notConnected }
        } catch TraktError.unauthorized {
            guard expectedGeneration == sessionGeneration else { throw TraktError.notConnected }
            try await refreshAccessToken(expectedGeneration: expectedGeneration)
            guard expectedGeneration == sessionGeneration else { throw TraktError.notConnected }
            guard let refreshedToken = accessToken, !refreshedToken.isEmpty else {
                throw TraktError.unauthorized
            }
            try await performDelete(path: path, token: refreshedToken)
            guard expectedGeneration == sessionGeneration else { throw TraktError.notConnected }
        }
    }

    private func performDelete(path: String, token: String) async throws {
        guard let url = URL(string: baseURL + path) else { throw TraktError.invalidURL }
        var request = URLRequest(url: url)
        request.httpMethod = "DELETE"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("2", forHTTPHeaderField: "trakt-api-version")
        request.setValue(self.clientId, forHTTPHeaderField: "trakt-api-key")
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        Self.prepareSensitiveRequest(&request)

        let (_, response) = try await BoundedHTTPResponseLoader.data(
            for: request,
            session: session,
            redirectPolicy: .sameOrigin,
            isolatesSensitiveRequest: true,
            maximumBytes: HTTPResponseBudget.syncProvider
        )
        guard let http = response as? HTTPURLResponse else {
            throw TraktError.httpError(0)
        }

        switch http.statusCode {
        case 200...299, 204:
            break
        case 401:
            throw TraktError.unauthorized
        default:
            throw TraktError.httpError(http.statusCode)
        }
    }

    private func beginAuthorizationSession() -> PendingOAuthAuthorizationSession {
        let authorizationSession = PendingOAuthAuthorizationSession.make()
        TraktAuthorizationSessionStore.store(authorizationSession, for: self.clientId)
        return authorizationSession
    }

    private func validateAuthorizationSession(returnedState: String?) throws -> PendingOAuthAuthorizationSession {
        guard let authorizationSession = TraktAuthorizationSessionStore.session(for: self.clientId) else {
            throw TraktError.authorizationSessionMissing
        }
        guard !authorizationSession.isExpired else {
            clearAuthorizationSession()
            throw TraktError.authorizationSessionExpired
        }
        if let returnedState, returnedState != authorizationSession.state {
            clearAuthorizationSession()
            throw TraktError.authorizationStateMismatch
        }
        return authorizationSession
    }

    private func clearAuthorizationSession() {
        TraktAuthorizationSessionStore.remove(clientId: self.clientId)
    }

    private func shouldPreemptivelyRefresh(accessToken: String) -> Bool {
        guard let refreshToken, !refreshToken.isEmpty else { return false }
        return isExplicitlyExpiredPlaceholder(accessToken)
    }

    private func isExplicitlyExpiredPlaceholder(_ accessToken: String) -> Bool {
        let normalized = accessToken
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        return normalized == "expired" || normalized == "expired-token"
    }

    private nonisolated static func prepareSensitiveRequest(_ request: inout URLRequest) {
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.httpShouldHandleCookies = false
        request.setValue("no-store", forHTTPHeaderField: "Cache-Control")
        request.setValue("no-cache", forHTTPHeaderField: "Pragma")
    }
}

private struct PendingOAuthAuthorizationSession: Sendable {
    private static let lifetime: TimeInterval = 15 * 60

    let state: String
    let codeVerifier: String
    let codeChallenge: String
    let codeChallengeMethod = "S256"
    let createdAt: Date

    var isExpired: Bool {
        createdAt.addingTimeInterval(Self.lifetime) < Date()
    }

    static func make() -> PendingOAuthAuthorizationSession {
        let verifier = OAuthSecurityRandom.urlSafeToken(byteCount: 32)
        return PendingOAuthAuthorizationSession(
            state: OAuthSecurityRandom.urlSafeToken(byteCount: 16),
            codeVerifier: verifier,
            codeChallenge: OAuthPKCE.codeChallenge(for: verifier),
            createdAt: Date()
        )
    }
}

private enum TraktAuthorizationSessionStore {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var sessions: [String: PendingOAuthAuthorizationSession] = [:]

    static func store(_ session: PendingOAuthAuthorizationSession, for clientId: String) {
        lock.lock()
        sessions[clientId] = session
        lock.unlock()
    }

    static func session(for clientId: String) -> PendingOAuthAuthorizationSession? {
        lock.lock()
        defer { lock.unlock() }
        return sessions[clientId]
    }

    static func remove(clientId: String) {
        lock.lock()
        sessions.removeValue(forKey: clientId)
        lock.unlock()
    }
}

private enum OAuthSecurityRandom {
    static func urlSafeToken(byteCount: Int) -> String {
        var bytes = [UInt8](repeating: 0, count: byteCount)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        if status != errSecSuccess {
            for index in bytes.indices {
                bytes[index] = UInt8.random(in: .min ... .max)
            }
        }
        return Data(bytes).base64URLEncodedString()
    }
}

private enum OAuthPKCE {
    static func codeChallenge(for verifier: String) -> String {
        let digest = SHA256.hash(data: Data(verifier.utf8))
        return Data(digest).base64URLEncodedString()
    }
}

private extension Data {
    func base64URLEncodedString() -> String {
        base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

// MARK: - Models

struct TraktItem: Sendable {
    let rank: Int?
    let listedAt: String?
    let movie: TraktMovie?
    let show: TraktShow?
}
extension TraktItem: Decodable {}

struct TraktMovie: Sendable {
    let title: String
    let year: Int?
    let ids: TraktIds
}
extension TraktMovie: Decodable {
    private enum CodingKeys: String, CodingKey {
        case title, year, ids
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        title = try container.decodeIfPresent(String.self, forKey: .title) ?? "Unknown"
        year = try container.decodeIfPresent(Int.self, forKey: .year)
        ids = try container.decodeIfPresent(TraktIds.self, forKey: .ids)
            ?? TraktIds(trakt: nil, slug: nil, imdb: nil, tmdb: nil)
    }
}

struct TraktShow: Sendable {
    let title: String
    let year: Int?
    let ids: TraktIds
}
extension TraktShow: Decodable {
    private enum CodingKeys: String, CodingKey {
        case title, name, year, ids
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        title = try container.decodeIfPresent(String.self, forKey: .title)
            ?? container.decodeIfPresent(String.self, forKey: .name)
            ?? "Unknown"
        year = try container.decodeIfPresent(Int.self, forKey: .year)
        ids = try container.decodeIfPresent(TraktIds.self, forKey: .ids)
            ?? TraktIds(trakt: nil, slug: nil, imdb: nil, tmdb: nil)
    }
}

struct TraktIds: Sendable {
    let trakt: Int?
    let slug: String?
    let imdb: String?
    let tmdb: Int?
}
extension TraktIds: Decodable {}

struct TraktHistoryItem: Sendable {
    let id: Int?
    let watchedAt: String?
    let action: String?
    let movie: TraktMovie?
    let show: TraktShow?
    let episode: TraktEpisode?
}
extension TraktHistoryItem: Decodable {}

struct TraktEpisode: Sendable {
    let season: Int?
    let number: Int?
    let title: String?
    let ids: TraktIds?
}
extension TraktEpisode: Decodable {}

struct TraktRatingItem: Sendable {
    let rating: Int
    let ratedAt: String?
    let movie: TraktMovie?
    let show: TraktShow?
}
extension TraktRatingItem: Decodable {}

struct TraktWatchedItem: Sendable {
    let plays: Int
    let lastWatchedAt: String?
    let lastUpdatedAt: String?
    let movie: TraktMovie?
    let show: TraktShow?
}
extension TraktWatchedItem: Decodable {}

struct TraktCustomList: Sendable {
    let ids: TraktListIds
    let name: String
    let description: String?
    let privacy: String?
    let itemCount: Int?
    let updatedAt: String?
}
extension TraktCustomList: Decodable {}

struct TraktListIds: Sendable {
    let trakt: Int
    let slug: String?
}
extension TraktListIds: Decodable {}

struct TraktListItem: Sendable {
    let rank: Int?
    let listedAt: String?
    let type: String?
    let movie: TraktMovie?
    let show: TraktShow?
}
extension TraktListItem: Decodable {}

private struct TokenResponse: Sendable {
    let accessToken: String
    let refreshToken: String?
    let tokenType: String?
    let expiresIn: Int?
    let createdAt: Int?
}
extension TokenResponse: Decodable {}

private struct TraktSyncResponse: Sendable {
    let added: SyncCounts?
    let deleted: SyncCounts?

    struct SyncCounts: Sendable {
        let movies: Int?
        let shows: Int?
        let episodes: Int?
    }
}
extension TraktSyncResponse: Decodable {}
extension TraktSyncResponse.SyncCounts: Decodable {}

private struct ScrobbleResponse: Sendable {
    let id: Int?
    let action: String?
}
extension ScrobbleResponse: Decodable {}

struct DeviceCodeResponse: Decodable, Sendable {
    let deviceCode: String
    let userCode: String
    let verificationUrl: String
    let expiresIn: Int
    let interval: Int
}

enum DevicePollResult: Sendable {
    case pending
    case slowDown
    case success(access: String, refresh: String?)
}

enum TraktError: LocalizedError {
    case invalidURL
    case untrustedVerificationURL
    case httpError(Int)
    case unauthorized
    case notConnected
    case invalidIdentifier(String)
    case authorizationSessionMissing
    case authorizationSessionExpired
    case authorizationStateMismatch
    case deviceCodeExpired
    case deviceCodeDenied
    case deviceCodeInvalid
    case deviceCodeAlreadyUsed
    case paginationLimitExceeded

    var errorDescription: String? {
        switch self {
        case .invalidURL: return "Invalid Trakt URL"
        case .untrustedVerificationURL: return "Trakt returned an untrusted authorization destination. Try again later."
        case .httpError(let code): return "Trakt API error: HTTP \(code)"
        case .unauthorized: return "Trakt authorization expired"
        case .notConnected: return "Not connected to Trakt"
        case .invalidIdentifier(let message): return IndexerLogSanitizer.displayText(message)
        case .authorizationSessionMissing: return "Start Trakt authorization again before entering the code."
        case .authorizationSessionExpired: return "The Trakt authorization session expired. Start the login flow again."
        case .authorizationStateMismatch: return "The Trakt authorization response did not match the active login session."
        case .deviceCodeExpired: return "Authorization code expired. Try again."
        case .deviceCodeDenied: return "Authorization was denied by the user."
        case .deviceCodeInvalid: return "Invalid device code. Try again."
        case .deviceCodeAlreadyUsed: return "This code has already been used."
        case .paginationLimitExceeded: return "The Trakt list is too large to reconcile safely."
        }
    }
}
