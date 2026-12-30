import Foundation

protocol OpenSubtitlesServicing: Sendable {
    func search(
        imdbId: String?,
        tmdbId: Int?,
        query: String?,
        season: Int?,
        episode: Int?,
        languages: [String]
    ) async throws -> [Subtitle]

    func downloadSubtitle(fileId: Int) async throws -> String
    func downloadSubtitle(fileId: Int, language: String) async throws -> String

    func downloadFirstMatch(
        query: String,
        languages: [String]
    ) async throws -> Subtitle

    func downloadFirstMatch(
        query: String,
        languages: [String],
        season: Int?,
        episode: Int?
    ) async throws -> Subtitle

    func downloadFirstMatch(
        imdbId: String?,
        tmdbId: Int?,
        query: String,
        languages: [String],
        season: Int?,
        episode: Int?
    ) async throws -> Subtitle
}

extension OpenSubtitlesServicing {
    func downloadSubtitle(fileId: Int, language: String) async throws -> String {
        try await downloadSubtitle(fileId: fileId)
    }

    func downloadFirstMatch(
        query: String,
        languages: [String],
        season: Int?,
        episode: Int?
    ) async throws -> Subtitle {
        try await downloadFirstMatch(query: query, languages: languages)
    }

    func downloadFirstMatch(
        imdbId: String?,
        tmdbId: Int?,
        query: String,
        languages: [String],
        season: Int?,
        episode: Int?
    ) async throws -> Subtitle {
        try await downloadFirstMatch(
            query: query,
            languages: languages,
            season: season,
            episode: episode
        )
    }
}

/// OpenSubtitles.com REST API client
actor OpenSubtitlesService {
    private static let defaultSession: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        _ = configuration.gated(.subtitles)
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 90
        return URLSession(configuration: configuration)
    }()
    private static let defaultBaseURL = "https://api.opensubtitles.com/api/v1"

    private let apiKey: String
    private let baseURL: URL
    private let session: URLSession
    /// An accepted QA mock (`QALoopbackServiceOverride`): its own loopback
    /// answers and download links are admitted. Nil outside such a launch.
    private let qaMockBaseURL: URL?
    private var authToken: String?
    private var schedule = OpenSubtitlesRequestSchedule()

    init(apiKey: String, session: URLSession? = nil) {
        #if DEBUG
        self.init(apiKey: apiKey, session: session, qaMockBaseURL: QALoopbackServiceOverride.baseURL(for: .subtitles))
        #else
        self.init(apiKey: apiKey, session: session, baseURL: Self.defaultBaseURL)
        #endif
    }

    #if DEBUG
    /// QA only: talks to `qaMockBaseURL` when it is given, which must come
    /// from `QALoopbackServiceOverride`; otherwise the real service.
    init(apiKey: String, session: URLSession?, qaMockBaseURL: URL?) {
        self.init(apiKey: apiKey, session: session, baseURL: qaMockBaseURL?.absoluteString ?? Self.defaultBaseURL,
                  qaMockBaseURL: qaMockBaseURL)
    }
    #endif

    init(apiKey: String, session: URLSession? = nil, baseURL: String) {
        self.init(apiKey: apiKey, session: session, baseURL: baseURL, qaMockBaseURL: nil)
    }

    private init(apiKey: String, session: URLSession?, baseURL: String, qaMockBaseURL: URL?) {
        self.qaMockBaseURL = qaMockBaseURL
        self.apiKey = apiKey
        self.session = session ?? Self.defaultSession
        let sanitizedBaseURL = baseURL
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        self.baseURL = URL(string: sanitizedBaseURL) ?? URL(string: Self.defaultBaseURL) ?? URL(fileURLWithPath: "/")
    }

    // MARK: - Authentication

    func login(username: String, password: String) async throws -> String {
        let body: [String: String] = ["username": username, "password": password]
        let response: LoginResponse = try await post(path: "/login", body: body)
        authToken = response.token
        return response.token
    }

    // MARK: - Search

    func search(imdbId: String? = nil, tmdbId: Int? = nil, query: String? = nil,
                season: Int? = nil, episode: Int? = nil, languages: [String] = ["en"]) async throws -> [Subtitle] {
        var params: [String: String] = [
            "languages": languages.joined(separator: ","),
        ]
        let usesParentIdentity = season != nil || episode != nil
        if let imdbId = IMDbIdentifierPolicy.appScopedID(in: imdbId) {
            params[usesParentIdentity ? "parent_imdb_id" : "imdb_id"] = String(imdbId.dropFirst(2))
        }
        if let tmdbId { params[usesParentIdentity ? "parent_tmdb_id" : "tmdb_id"] = String(tmdbId) }
        if let query, !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { params["query"] = query }
        if let season { params["season_number"] = String(season) }
        if let episode { params["episode_number"] = String(episode) }

        let response: SubtitleSearchResponse = try await get(path: "/subtitles", params: params)
        let requestedLanguages = Set(languages.map(Self.languageIdentifier))
        return response.data.compactMap { item in
            let attributes = item.attributes
            guard requestedLanguages.isEmpty || requestedLanguages.contains(Self.languageIdentifier(attributes.language)) else {
                return nil
            }
            if let season, let reported = attributes.featureDetails?.seasonNumber, season != reported { return nil }
            if let episode, let reported = attributes.featureDetails?.episodeNumber, episode != reported { return nil }
            return usableSubtitle(from: item)
        }
    }

    private static func languageIdentifier(_ language: String) -> String {
        PlayerTitlePreferences.Track(name: "", language: language).preferredLanguageIdentifier
            ?? language.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    func searchByHash(movieHash: String, movieSize: Int64) async throws -> [Subtitle] {
        let params: [String: String] = [
            "moviehash": movieHash,
            "moviebytesize": String(movieSize),
        ]
        let response: SubtitleSearchResponse = try await get(path: "/subtitles", params: params)
        return response.data.compactMap { usableSubtitle(from: $0) }
    }

    // MARK: - Download

    func getDownloadURL(fileId: Int) async throws -> URL {
        let body: [String: Any] = ["file_id": fileId]
        let response: DownloadResponse = try await post(path: "/download", body: body)
        guard let url = URL(string: response.link),
              permitsSubtitleDownloadURL(url) else {
            throw SubtitleError.invalidDownloadURL
        }
        return url
    }

    func downloadSubtitle(fileId: Int) async throws -> String {
        try await downloadSubtitle(fileId: fileId, language: "")
    }

    func downloadSubtitle(fileId: Int, language: String) async throws -> String {
        let url = try await getDownloadURL(fileId: fileId)
        let request = URLRequest(url: url)
        let data: Data
        let response: HTTPURLResponse
        do {
            (data, response) = try await sendRequest(request, maximumBytes: SubtitleParser.maximumInputBytes)
        } catch let SubtitleError.httpError(status) where status == 404 || status == 410 {
            // This is the issued file URL after destination validation. A
            // 404 from the catalog or the link-issuing endpoint isn't proof
            // that this one file is gone.
            throw SubtitleError.subtitleFileUnavailable
        }
        guard let finalURL = response.url,
              permitsSubtitleDownloadURL(finalURL) else {
            throw SubtitleError.invalidDownloadURL
        }
        guard data.count <= SubtitleParser.maximumInputBytes else {
            throw SubtitleError.subtitleDownloadTooLarge
        }
        guard let content = decodeSubtitleContent(from: data, language: language) else {
            throw SubtitleError.decodingFailed
        }
        return content
    }

    func downloadFirstMatch(
        query: String,
        languages: [String] = ["en"]
    ) async throws -> Subtitle {
        try await downloadFirstMatch(query: query, languages: languages, season: nil, episode: nil)
    }

    func downloadFirstMatch(
        query: String,
        languages: [String] = ["en"],
        season: Int?,
        episode: Int?
    ) async throws -> Subtitle {
        let candidates = try await search(
            imdbId: nil,
            tmdbId: nil,
            query: query,
            season: season,
            episode: episode,
            languages: languages
        )
        return try await downloadFirstRenderableSubtitle(from: candidates)
    }

    func downloadFirstMatch(
        imdbId: String?,
        tmdbId: Int?,
        query: String,
        languages: [String] = ["en"],
        season: Int?,
        episode: Int?
    ) async throws -> Subtitle {
        let candidates = try await search(
            imdbId: imdbId,
            tmdbId: tmdbId,
            query: query,
            season: season,
            episode: episode,
            languages: languages
        )
        return try await downloadFirstRenderableSubtitle(from: candidates)
    }

    private func downloadFirstRenderableSubtitle(from candidates: [Subtitle]) async throws -> Subtitle {
        guard let selected = candidates.first(where: { $0.fileId != nil && $0.isSupportedSubtitle }),
              let fileId = selected.fileId else {
            throw SubtitleError.noSubtitlesFound
        }

        let content = try await downloadSubtitle(fileId: fileId, language: selected.language)
        let fileURL = try writeTemporarySubtitleFile(
            content: content,
            fileName: selected.fileName,
            format: selected.format
        )

        var hydrated = selected
        hydrated.url = fileURL.absoluteString
        hydrated.format = SubtitleFormat.parse(from: fileURL.lastPathComponent)
        return hydrated
    }

    // MARK: - Networking

    private func get<T: Decodable & Sendable>(path: String, params: [String: String]) async throws -> T {
        var components = URLComponents()
        components.scheme = baseURL.scheme
        components.host = baseURL.host
        components.port = baseURL.port
        components.path = normalizedPath(for: path)
        components.queryItems = params.map { URLQueryItem(name: $0.key, value: $0.value) }

        guard let url = components.url else {
            throw SubtitleError.invalidURL
        }
        var request = URLRequest(url: url)
        request.setValue(apiKey, forHTTPHeaderField: "Api-Key")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("VPStudio v1.0", forHTTPHeaderField: "User-Agent")
        if let token = authToken {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }

        let (data, _) = try await sendRequest(
            request,
            maximumBytes: HTTPResponseBudget.subtitleMetadata
        )
        return try decodeResponse(data, as: T.self)
    }

    private func post<T: Decodable & Sendable>(path: String, body: Any) async throws -> T {
        var components = URLComponents()
        components.scheme = baseURL.scheme
        components.host = baseURL.host
        components.port = baseURL.port
        components.path = normalizedPath(for: path)

        guard let url = components.url else { throw SubtitleError.invalidURL }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue(apiKey, forHTTPHeaderField: "Api-Key")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("VPStudio v1.0", forHTTPHeaderField: "User-Agent")
        if let token = authToken {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, _) = try await sendRequest(
            request,
            maximumBytes: HTTPResponseBudget.subtitleMetadata
        )
        return try decodeResponse(data, as: T.self)
    }

    private func sendRequest(
        _ request: URLRequest,
        maximumBytes: Int
    ) async throws -> (Data, HTTPURLResponse) {
        var attempt = 0
        while true {
            attempt += 1
            try await schedule.waitForRequestSlot()

            let (data, response): (Data, URLResponse)
            let redirectGuard = OpenSubtitlesRedirectGuard(originalRequest: request)
            do {
                (data, response) = try await BoundedHTTPResponseLoader.data(
                    for: request,
                    session: session,
                    delegate: redirectGuard,
                    maximumBytes: maximumBytes
                )
            } catch is BoundedHTTPResponseError {
                if maximumBytes == SubtitleParser.maximumInputBytes {
                    throw SubtitleError.subtitleDownloadTooLarge
                }
                throw SubtitleError.httpError(0)
            } catch let urlError as URLError where urlError.code == .cancelled && redirectGuard.blockedRedirectURL != nil {
                throw SubtitleError.invalidDownloadURL
            } catch let urlError as URLError {
                // A transient transport failure (timeout/offline/connection-lost) is NOT a
                // config error — don't mislabel it as "Invalid subtitle API URL". Propagate
                // cancellation as cancellation; map the rest to a generic transport error.
                if urlError.code == .cancelled { throw CancellationError() }
                if urlError.code == .badURL { throw SubtitleError.invalidURL }
                throw SubtitleError.httpError(0)
            }
            guard let http = response as? HTTPURLResponse else {
                throw SubtitleError.httpError(0)
            }
            guard OpenSubtitlesRedirectPolicy.permitsFinalResponse(for: request, responseURL: http.url)
                    || isFromQAMock(http.url) else {
                throw SubtitleError.invalidDownloadURL
            }

            switch http.statusCode {
            case 200...299:
                schedule.recordSuccess()
                return (data, http)
            case 401:
                authToken = nil
                throw SubtitleError.unauthorized
            case 429:
                schedule.recordRateLimit(http)
                if attempt < 2 {
                    continue
                }
                throw SubtitleError.httpError(429)
            default:
                throw SubtitleError.httpError(http.statusCode)
            }
        }
    }

    private func normalizedPath(for endpoint: String) -> String {
        let basePath = baseURL.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let trimmedEndpoint = endpoint.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        switch (basePath.isEmpty, trimmedEndpoint.isEmpty) {
        case (true, true):
            return "/"
        case (true, false):
            return "/\(trimmedEndpoint)"
        case (false, true):
            return "/\(basePath)"
        case (false, false):
            return "/\(basePath)/\(trimmedEndpoint)"
        }
    }

    private func decodeResponse<T: Decodable & Sendable>(_ data: Data, as type: T.Type) throws -> T {
        let decoder = JSONDecoder()
        if let decoded = try? decoder.decode(T.self, from: data) {
            return decoded
        }
        if let wrapped = try? decoder.decode(EnvelopeResponse<T>.self, from: data) {
            return wrapped.data
        }
        throw SubtitleError.decodingFailed
    }

    private func usableSubtitle(from item: SubtitleItem) -> Subtitle? {
        guard item.id > 0 else { return nil }
        let attr = item.attributes
        let supportedFile = attr.files.first(where: { $0.fileId > 0 && SubtitleFormat.parse(from: $0.fileName).isSupportedSubtitle })
        let hasFiles = !attr.files.isEmpty
        guard !hasFiles || supportedFile != nil else { return nil }
        let file = supportedFile
        let fileName = file?.fileName ?? attr.release ?? "Unknown"
        let format = file.map { SubtitleFormat.parse(from: $0.fileName) } ?? SubtitleFormat.parse(from: fileName)

        return Subtitle(
            id: String(item.id),
            language: attr.language,
            fileName: fileName,
            url: "",
            format: format,
            fileId: file?.fileId,
            rating: attr.ratings,
            downloadCount: attr.downloadCount,
            isHearingImpaired: attr.hearingImpaired,
            source: "OpenSubtitles",
            releaseName: attr.release.flatMap(SubtitleReleaseNameMatch.catalogName)
        )
    }

    func decodeSubtitleContent(from data: Data, language: String? = nil) -> String? {
        SubtitleTextDecoding.decode(data, language: language)
    }

    func isLikelyTextSubtitleData(_ data: Data) -> Bool {
        SubtitleTextDecoding.isPlausibleByteText(data)
    }

    func isLikelySubtitleText(_ content: String) -> Bool {
        SubtitleTextDecoding.isPlausibleText(content)
    }

    func writeTemporarySubtitleFile(
        content: String,
        fileName: String,
        format: SubtitleFormat
    ) throws -> URL {
        let declared = format == .unknown ? SubtitleFormat.parse(from: fileName) : format
        let extensionForFile = declared.confirmedByDecodedContent(content).fileExtension

        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
            .appendingPathExtension(extensionForFile)
        try SubtitleTextDecoding.stripLeadingBOM(content).write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    private func permitsSubtitleDownloadURL(_ url: URL) -> Bool {
        OpenSubtitlesRedirectPolicy.permitsPublicHTTPURL(url) || isFromQAMock(url)
    }

    /// Only the accepted QA mock's own origin, and never in release.
    private func isFromQAMock(_ url: URL?) -> Bool {
        #if DEBUG
        guard let qaMockBaseURL else { return false }
        return QALoopbackServiceOverride.isSameOrigin(url, as: qaMockBaseURL)
        #else
        return false
        #endif
    }
}

private final class OpenSubtitlesRedirectGuard: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let originalRequest: URLRequest
    private let lock = NSLock()
    private var blockedURL: URL?

    init(originalRequest: URLRequest) {
        self.originalRequest = originalRequest
    }

    var blockedRedirectURL: URL? {
        lock.lock()
        defer { lock.unlock() }
        return blockedURL
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        guard OpenSubtitlesRedirectPolicy.allowsRedirect(from: originalRequest, to: request) else {
            lock.lock()
            blockedURL = request.url
            lock.unlock()
            completionHandler(nil)
            task.cancel()
            return
        }

        completionHandler(request)
    }
}

enum OpenSubtitlesRedirectPolicy {
    static func allowsRedirect(from originalRequest: URLRequest, to redirectRequest: URLRequest) -> Bool {
        permitsFinalResponse(for: originalRequest, responseURL: redirectRequest.url)
    }

    static func permitsFinalResponse(for originalRequest: URLRequest, responseURL: URL?) -> Bool {
        guard let responseURL,
              permitsPublicHTTPURL(responseURL) else {
            return false
        }

        // An issued file link carries no credential and may lead to any public
        // host. Everything else stays on the service's own origin.
        guard containsSensitiveCredential(originalRequest) else {
            return true
        }

        guard let originalURL = originalRequest.url else { return false }
        return HTTPRedirectPolicy.sameOrigin.permits(initialURL: originalURL, destinationURL: responseURL)
    }

    static func permitsPublicHTTPURL(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(),
              (scheme == "http" || scheme == "https"),
              let host = url.host,
              !host.isEmpty,
              !PrivateNetworkHostPolicy.isPrivateOrReserved(host: host),
              !PublicNetworkHostResolver.resolvesToPrivateOrReservedAddress(host: host) else {
            return false
        }
        return true
    }

    private static func containsSensitiveCredential(_ request: URLRequest) -> Bool {
        if request.value(forHTTPHeaderField: "Api-Key")?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false {
            return true
        }
        if request.value(forHTTPHeaderField: "Authorization")?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false {
            return true
        }
        // The sign-in sends the name and password in its body.
        return request.httpBody?.isEmpty == false
    }
}

extension OpenSubtitlesService: OpenSubtitlesServicing {}

// MARK: - Response Models

private struct LoginResponse: Sendable {
    let token: String
}
extension LoginResponse: Decodable {}

private struct EnvelopeResponse<T: Decodable & Sendable>: Sendable {
    let data: T
}
extension EnvelopeResponse: Decodable {}

private struct SubtitleSearchResponse: Decodable, Sendable {
    let data: [SubtitleItem]

    private enum CodingKeys: String, CodingKey { case data }

    init(from decoder: any Decoder) throws {
        let keyed = try decoder.container(keyedBy: CodingKeys.self)
        var rows = try keyed.nestedUnkeyedContainer(forKey: .data)
        let hasRows = !rows.isAtEnd
        var results: [SubtitleItem] = []
        while !rows.isAtEnd {
            // Consume the element even when one row has invalid metadata.
            let row = try rows.superDecoder()
            if let item = try? SubtitleItem(from: row) { results.append(item) }
        }
        guard !hasRows || !results.isEmpty else {
            throw DecodingError.dataCorruptedError(forKey: .data, in: keyed, debugDescription: "No readable subtitle rows")
        }
        data = results
    }
}

private struct SubtitleItem: Sendable {
    let id: Int
    let attributes: SubtitleAttributes
}
extension SubtitleItem: Decodable {
    private enum CodingKeys: String, CodingKey { case id, attributes }

    /// A result's id arrives as text ("9000") from the service, while a
    /// file's id is a number. Reading the result id only as a number turned
    /// every row away, and a search with rows that all fail is an error. Both
    /// forms are read; anything that is not a whole number is still refused.
    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        if let number = try? values.decode(Int.self, forKey: .id) {
            id = number
        } else {
            let text = try values.decode(String.self, forKey: .id)
            guard let number = Int(text.trimmingCharacters(in: .whitespacesAndNewlines)) else {
                throw DecodingError.dataCorruptedError(forKey: .id, in: values, debugDescription: "The result id is not a whole number")
            }
            id = number
        }
        attributes = try values.decode(SubtitleAttributes.self, forKey: .attributes)
    }
}

private struct SubtitleFeatureDetails: Decodable, Sendable {
    let seasonNumber: Int?
    let episodeNumber: Int?

    enum CodingKeys: String, CodingKey {
        case seasonNumber = "season_number"
        case episodeNumber = "episode_number"
    }
}

private struct SubtitleAttributes: Sendable {
    let featureDetails: SubtitleFeatureDetails?
    let language: String
    let release: String?
    // Display-only metadata — optional so one item missing a key doesn't fail the WHOLE
    // /subtitles array decode (which would return zero subtitles instead of the valid ones).
    let ratings: Double?
    let downloadCount: Int?
    let hearingImpaired: Bool?
    let files: [SubtitleFile]

    enum CodingKeys: String, CodingKey {
        case language, release, ratings, files
        case featureDetails = "feature_details"
        case downloadCount = "download_count"
        case hearingImpaired = "hearing_impaired"
    }

    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        language = try values.decode(String.self, forKey: .language)
        featureDetails = try values.decodeIfPresent(SubtitleFeatureDetails.self, forKey: .featureDetails)
        files = try values.decode([SubtitleFile].self, forKey: .files)
        release = try? values.decode(String.self, forKey: .release)
        ratings = try? values.decode(Double.self, forKey: .ratings)
        downloadCount = try? values.decode(Int.self, forKey: .downloadCount)
        // This is a semantic preference, not a display-only rating. A
        // malformed role is not permission to assume dialogue subtitles.
        hearingImpaired = try values.decodeIfPresent(Bool.self, forKey: .hearingImpaired)
    }
}
extension SubtitleAttributes: Decodable {}

private struct SubtitleFile: Sendable {
    let fileId: Int
    let fileName: String

    enum CodingKeys: String, CodingKey {
        case fileId = "file_id"
        case fileName = "file_name"
    }
}
extension SubtitleFile: Decodable {}

private struct DownloadResponse: Sendable {
    let link: String
}
extension DownloadResponse: Decodable {}

// MARK: - Errors

enum SubtitleError: LocalizedError, Equatable {
    case invalidURL
    case httpError(Int)
    case unauthorized
    case decodingFailed
    case invalidDownloadURL
    case subtitleFileUnavailable
    case subtitleDownloadTooLarge
    case noSubtitlesFound

    var errorDescription: String? {
        switch self {
        case .invalidURL: return "Invalid subtitle API URL"
        case .httpError(let code): return "Subtitle API error: HTTP \(code)"
        case .unauthorized: return "OpenSubtitles authorization expired"
        case .decodingFailed: return "Failed to decode subtitle content"
        case .invalidDownloadURL: return "Invalid subtitle download URL"
        case .subtitleFileUnavailable: return "This subtitle file is no longer available."
        case .subtitleDownloadTooLarge: return "Subtitle download is too large"
        case .noSubtitlesFound: return "No subtitles found"
        }
    }
}

struct OpenSubtitlesRequestSchedule: Sendable {
    private var lastRequestDate: Date?
    private var nextAllowedRequestDate: Date?
    private let minimumRequestInterval: TimeInterval = 0.15

    mutating func recordSuccess(at now: Date = Date()) {
        lastRequestDate = now
    }

    mutating func recordRateLimit(_ response: HTTPURLResponse, at now: Date = Date()) {
        let delay = Self.retryAfterDelay(from: response) ?? minimumRequestInterval
        nextAllowedRequestDate = now.addingTimeInterval(max(delay, minimumRequestInterval))
    }

    func waitForRequestSlot(
        now: Date = Date(),
        isolation: isolated (any Actor)? = #isolation,
        sleep: @Sendable (UInt64) async throws -> Void = { try await Task.sleep(nanoseconds: $0) }
    ) async throws {
        let earliestAllowed = max(
            nextAllowedRequestDate ?? now,
            lastRequestDate?.addingTimeInterval(minimumRequestInterval) ?? now
        )
        let delay = earliestAllowed.timeIntervalSince(now)
        if delay > 0 {
            try await sleep(Self.nanoseconds(for: delay))
        }
    }

    static func retryAfterDelay(from response: HTTPURLResponse) -> TimeInterval? {
        guard let value = response.value(forHTTPHeaderField: "Retry-After")?.trimmingCharacters(in: .whitespacesAndNewlines),
              !value.isEmpty else {
            return nil
        }
        return Double(value).map { max($0, 0) }
    }

    private static func nanoseconds(for interval: TimeInterval) -> UInt64 {
        // Cap before converting — an unbounded server `Retry-After` would overflow UInt64 and trap.
        let capped = min(max(interval, 0), 60)
        return UInt64((capped * 1_000_000_000).rounded())
    }
}
