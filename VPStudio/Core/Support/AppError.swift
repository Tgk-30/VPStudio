import Foundation
import GRDB

enum NetworkError: LocalizedError, Equatable, Sendable {
    case invalidURL(String)
    case unauthorized
    case notFound(String)
    case rateLimited
    case timeout
    case offline
    case invalidResponse
    case server(statusCode: Int, message: String)
    case transport(String)

    var errorDescription: String? {
        switch self {
        case .invalidURL:
            return "A service address isn’t valid."
        case .unauthorized:
            return "Unauthorized request."
        case .notFound(let resource):
            // A described thing ("title details") reads well; an ID doesn’t.
            return AppError.isPlainWords(resource) ? "Couldn’t find the \(resource)." : "That item couldn’t be found."
        case .rateLimited:
            return "Request was rate limited."
        case .timeout:
            return "Request timed out."
        case .offline:
            return "No internet connection."
        case .invalidResponse:
            return "Received an invalid response."
        case .server(let statusCode, let message):
            return "Server error (\(statusCode)): \(Self.redacted(message))"
        case .transport(let message):
            return "Network error: \(Self.redacted(message))"
        }
    }

    var recoverySuggestion: String? {
        switch self {
        case .invalidURL:
            return "Review service endpoints and API configuration in Settings."
        case .unauthorized:
            return "Verify your API key or token in Settings and try again."
        case .notFound:
            return "Refresh metadata or try a different title."
        case .rateLimited:
            return "Wait briefly, then retry."
        case .timeout, .offline, .transport:
            return "Check your connection and retry."
        case .invalidResponse, .server:
            return "Retry in a moment. If this persists, verify provider settings."
        }
    }

    private static func redacted(_ value: String) -> String {
        IndexerLogSanitizer.redactedMessage(value)
    }
}

enum IndexerError: LocalizedError, Equatable, Sendable {
    case allIndexersFailed(String)
    case incompleteSearch(String)
    case queryFailed(String)
    case notConfigured

    var errorDescription: String? {
        switch self {
        case .allIndexersFailed(let details):
            return "All indexers failed: \(Self.redacted(details))"
        case .incompleteSearch(let details):
            return "Some search sources couldn’t be checked: \(Self.redacted(details))"
        case .queryFailed(let details):
            return "Torrent search failed: \(Self.redacted(details))"
        case .notConfigured:
            return "No active indexers are configured."
        }
    }

    var recoverySuggestion: String? {
        switch self {
        case .allIndexersFailed, .notConfigured:
            return "Check indexer URLs, API keys, and activation status in Settings > Indexers."
        case .incompleteSearch:
            return "No matches came back from the sources that responded. Search again to check for more."
        case .queryFailed:
            return "Try a broader query or run the search again."
        }
    }

    private static func redacted(_ value: String) -> String {
        IndexerLogSanitizer.redactedMessage(value)
    }
}

enum PlayerError: LocalizedError, Equatable, Sendable {
    case invalidStreamURL(String)
    case startupTimeout(PlayerEngineKind)
    case initializationFailed(PlayerEngineKind, String)
    case unsupportedFormat(String)
    case playbackFailed(String)

    var errorDescription: String? {
        switch self {
        case .invalidStreamURL:
            return "This version’s link isn’t valid."
        case .startupTimeout(let engine):
            return "\(engine.displayName) timed out before playback started."
        case .initializationFailed(let engine, let message):
            return "\(engine.displayName) failed: \(Self.redacted(message))"
        case .unsupportedFormat(let message):
            return "Unsupported media format: \(Self.redacted(message))"
        case .playbackFailed(let message):
            return "Playback failed: \(Self.redacted(message))"
        }
    }

    var recoverySuggestion: String? {
        switch self {
        case .invalidStreamURL:
            return "Choose a different stream and retry playback."
        case .startupTimeout, .initializationFailed:
            return "Try a different player engine in Settings > Playback."
        case .unsupportedFormat:
            return "Try another release or a different quality/HDR format."
        case .playbackFailed:
            return "Retry playback, or switch to another stream."
        }
    }

    private static func redacted(_ value: String) -> String {
        IndexerLogSanitizer.redactedMessage(value)
    }
}

enum AppError: LocalizedError, Equatable, Sendable {
    case network(NetworkError)
    case debrid(DebridError)
    case indexer(IndexerError)
    case player(PlayerError)
    case unknown(String)

    private static let metadataSetupGuidance =
        "Open Settings → Movie & TV Metadata, add \(MetadataSetupCopy.requiredKey), then tap Retry."

    init(_ error: Error, fallback: AppError? = nil) {
        if let mapped = Self.map(error) {
            self = mapped
            return
        }

        if let fallback {
            self = fallback
            return
        }

        self = .unknown((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
    }

    static func metadataSetupRequired(feature: String) -> AppError {
        .unknown("\(feature) needs \(MetadataSetupCopy.requiredProvider) metadata API key. \(metadataSetupGuidance)")
    }

    var requiresMetadataSetupAction: Bool {
        guard case .unknown(let message) = self else { return false }
        return (message.contains("OMDb API key") || message.contains("metadata API key"))
            && message.contains(Self.metadataSetupGuidance)
    }

    var errorDescription: String? {
        let message: String?
        switch self {
        case .network(let error):
            message = error.errorDescription
        case .debrid(let error):
            message = error.errorDescription
        case .indexer(let error):
            message = error.errorDescription
        case .player(let error):
            message = error.errorDescription
        case .unknown(let message):
            return Self.sanitizedDescription(message)
        }
        return Self.sanitizedDescription(message)
    }

    var recoverySuggestion: String? {
        switch self {
        case .network(let error):
            return error.recoverySuggestion
        case .debrid(.noEpisodeFile):
            // The sentence already says what to do, and retrying this version
            // can't help: no second line, so no Retry either.
            return nil
        case .debrid(let error):
            return Self.debridRecoverySuggestion(for: error)
        case .indexer(let error):
            return error.recoverySuggestion
        case .player(let error):
            return error.recoverySuggestion
        case .unknown(let message) where message == Self.storageFullMessage:
            return "Free up space in Settings → General → Storage, then try again."
        case .unknown(let message) where message == Self.versionNotReadyForDownloadMessage:
            return nil
        case .unknown(let message) where message == Self.savedDataMessage:
            return "Try again. If it keeps happening, quit and reopen VPStudio."
        case .unknown where requiresMetadataSetupAction:
            // The message already names the setting to change; a generic
            // "review app configuration" tail would only repeat it vaguely.
            return nil
        case .unknown:
            return "Try again. If the issue continues, review app configuration."
        }
    }

    private static func map(_ error: Error) -> AppError? {
        if let appError = error as? AppError {
            return appError
        }
        if let networkError = error as? NetworkError {
            return .network(networkError)
        }
        if let debridError = error as? DebridError {
            return .debrid(debridError)
        }
        if let indexerError = error as? IndexerManagerError {
            return .indexer(IndexerError(indexerError))
        }
        if let playerError = error as? PlayerEngineError {
            return .player(PlayerError(playerError))
        }
        if let networkError = error as? URLError {
            return .network(NetworkError(networkError))
        }
        if let metadataError = error as? MetadataProviderError {
            return .network(NetworkError(metadataError))
        }
        if let omdbError = error as? OMDbError {
            return AppError(omdbError)
        }
        if let tmdbError = error as? TMDBError {
            return .network(NetworkError(tmdbError))
        }
        if error is DecodingError {
            return .network(.invalidResponse)
        }
        if let database = error as? DatabaseError {
            // SQL and table names mean nothing to a viewer; say what happened.
            return .unknown(database.resultCode == .SQLITE_FULL ? storageFullMessage : savedDataMessage)
        }
        return nil
    }

    static let savedDataMessage = "VPStudio couldn’t read or update its saved data."
    /// Download of a release the debrid service doesn’t have ready (Turn AB).
    static let versionNotReadyForDownloadMessage =
        "This version isn’t ready on your debrid service yet. Choose a version marked Ready, or use Wait & Play to add it first."
    static let storageFullMessage = "VPStudio couldn’t save because this device is out of storage."

    private static func sanitizedDescription(_ value: String?) -> String? {
        guard let value else { return nil }
        return readable(IndexerLogSanitizer.redactedMessage(value))
    }

    private static let addressPattern = try? NSRegularExpression(pattern: #"\b(https?|magnet|file):[^\s"'<>]+"#,
                                                                  options: [.caseInsensitive])
    private static let hiddenValuePattern = try? NSRegularExpression(pattern: #"[^\s"'<>]*REDACTED[^\s"'<>]*"#)

    /// What a person reads never shows a hidden value as "REDACTED" (batch 53):
    /// an address or hidden value is left out of the sentence, and the
    /// punctuation it leaves behind is tidied. The log keeps the redacted form.
    static func readable(_ redacted: String) -> String {
        var text = redacted
        for pattern in [addressPattern, hiddenValuePattern].compactMap({ $0 }) {
            text = pattern.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: "")
        }
        guard text != redacted else { return redacted }
        text = text.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"\s+([.,;:!?)])"#, with: "$1", options: .regularExpression)
            .replacingOccurrences(of: #"[:,]\s*(?=[.;!?]|$)"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"\(\s*\)"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
        return text
    }

    static func isPlainWords(_ value: String) -> Bool {
        !value.isEmpty && value.allSatisfy { $0.isLetter || $0 == " " }
    }

    private static func debridRecoverySuggestion(for error: DebridError) -> String {
        switch error {
        case .unauthorized:
            return "Reconnect your debrid account token in Settings > Debrid Services."
        case .notPremium:
            return "Use a premium debrid account or switch to another active provider."
        case .invalidHash:
            return "Pick another torrent result and retry stream resolution."
        case .torrentNotFound, .fileUnmatched:
            return "Try a different cached source or run a new search."
        case .fileNotReady:
            return "The file is still processing. Retry shortly."
        case .rateLimited:
            return "Wait briefly, then retry."
        case .unavailableForLegalReasons:
            return "Try another source or switch to another active debrid provider."
        case .httpError:
            return "Verify debrid service availability and API token settings."
        case .networkError, .timeout:
            return "Check connectivity and retry stream resolution."
        case .noEpisodeFile:
            return "Choose another version."
        }
    }
}

private extension NetworkError {
    init(_ error: MetadataProviderError) {
        switch error {
        case .unsupportedIdentifier(let id):
            self = .notFound(id)
        case .titleUnavailable:
            self = .notFound("title details")
        }
    }

    init(_ error: OMDbError) {
        switch error {
        case .invalidURL:
            self = .invalidURL("https://www.omdbapi.com/")
        case .invalidResponse:
            self = .invalidResponse
        case .unauthorized:
            self = .unauthorized
        case .notFound:
            self = .notFound("OMDb title")
        case .apiError(let message):
            if message.localizedCaseInsensitiveContains("limit")
                || message.localizedCaseInsensitiveContains("too many") {
                self = .rateLimited
            } else {
                self = .server(statusCode: 200, message: message)
            }
        case .httpError(let statusCode, let message):
            switch statusCode {
            case 401:
                self = .unauthorized
            case 404:
                self = .notFound(message)
            case 429:
                self = .rateLimited
            default:
                self = .server(statusCode: statusCode, message: message)
            }
        case .unsupported(let message):
            self = .transport(message)
        }
    }

    init(_ error: URLError) {
        switch error.code {
        case .timedOut:
            self = .timeout
        case .notConnectedToInternet, .networkConnectionLost:
            self = .offline
        case .unsupportedURL, .badURL:
            let failingURL = (error.userInfo[NSURLErrorFailingURLErrorKey] as? URL)?.absoluteString
                ?? "unknown"
            self = .invalidURL(failingURL)
        default:
            self = .transport(error.localizedDescription)
        }
    }

    init(_ error: TMDBError) {
        switch error {
        case .invalidURL(let path):
            self = .invalidURL(path)
        case .invalidResponse:
            self = .invalidResponse
        case .unauthorized:
            self = .unauthorized
        case .notFound(let id):
            self = .notFound(id)
        case .rateLimited:
            self = .rateLimited
        case .httpError(let statusCode, let message):
            switch statusCode {
            case 401:
                self = .unauthorized
            case 404:
                self = .notFound(message)
            case 429:
                self = .rateLimited
            default:
                self = .server(statusCode: statusCode, message: message)
            }
        }
    }
}

private extension AppError {
    init(_ error: OMDbError) {
        switch error {
        case .unsupported(let message):
            self = .unknown(message)
        default:
            self = .network(NetworkError(error))
        }
    }
}

private extension IndexerError {
    init(_ error: IndexerManagerError) {
        switch error {
        case .allIndexersFailed(let details):
            self = .allIndexersFailed(details)
        case .incompleteSearch(let details):
            self = .incompleteSearch(details)
        }
    }
}

private extension PlayerError {
    init(_ error: PlayerEngineError) {
        switch error {
        case .invalidStreamURL(let value):
            self = .invalidStreamURL(value)
        case .startupTimeout(let engine):
            self = .startupTimeout(engine)
        case .initializationFailed(let engine, let message):
            self = .initializationFailed(engine, message)
        }
    }
}

/// One wording for "no usable catalog" on Home, Search, collections and
/// Details, so the screens never disagree. The key it names must follow
/// `MetadataProviderConfiguration.isConfigured`: change both together.
enum MetadataSetupCopy {
    static let requiredProvider = "a TMDB"
    static let requiredKey = "\(requiredProvider) key"
    static let title = "Connect a movie and TV catalog"
    static let openSettingsTitle = "Open Metadata Settings"

    enum Purpose: Sendable { case browse, search, details }

    static func message(for purpose: Purpose) -> String {
        let place = "Add \(requiredKey) in Settings → Movie & TV Metadata"
        switch purpose {
        case .browse: return "\(place) to browse movies and TV shows. Saved videos play without one."
        case .search: return "\(place) to search movies and TV shows beyond your saved library."
        case .details: return "\(place) to see this title’s details. Saved videos play without one."
        }
    }
}
