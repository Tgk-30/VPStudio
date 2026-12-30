import Foundation

enum DebridHTTPSession {
    static let hardened: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        _ = configuration.gated(.debrid)
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        configuration.urlCredentialStorage = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        return URLSession(configuration: configuration)
    }()
}

enum CacheStatus: Sendable, Equatable {
    case cached(fileId: String?, fileName: String?, fileSize: Int64?)
    case notCached
    case unknown
}

struct DebridAccountInfo: Sendable {
    var username: String
    var email: String?
    var premiumExpiry: Date?
    var isPremium: Bool?
}

protocol DebridServiceProtocol: Sendable {
    var serviceType: DebridServiceType { get }

    func validateToken() async throws -> Bool
    func getAccountInfo() async throws -> DebridAccountInfo
    func checkCache(hashes: [String]) async throws -> [String: CacheStatus]
    func addMagnet(hash: String) async throws -> String
    func addMagnet(hash: String, magnetURI: String?) async throws -> String
    func selectFiles(torrentId: String, fileIds: [Int]) async throws
    func selectMatchingEpisodeFile(
        torrentId: String,
        seasonNumber: Int,
        episodeNumber: Int,
        resolvedFileNameHint: String?,
        resolvedFileSizeHint: Int64?
    ) async throws -> Bool
    func cleanupRemoteTransfer(torrentId: String) async throws
    func getStreamURL(torrentId: String) async throws -> StreamInfo
    func unrestrict(link: String) async throws -> URL
}

/// Opt-in: inspect an existing ready transfer and mint only its matching file
/// link. No add, file selection, transfer deletion or completion polling.
protocol DebridReadyTransferProviding: DebridServiceProtocol {
    func getReadyStream(for reference: DebridReadyTransferReference) async throws -> StreamInfo
}

/// Providers with an atomic cache-only add operation need no separate probe.
protocol DebridCachedMagnetAdding: DebridServiceProtocol {
    func addCachedMagnet(hash: String, magnetURI: String?) async throws -> String
}

enum DebridLinkFileSelection: Sendable {
    case movie
    case episode(season: Int, number: Int, fileNameHint: String?, fileSizeHint: Int64?)

    var episodeRequest: DebridEpisodeFileRequest? {
        guard case .episode(let season, let number, let name, let size) = self else { return nil }
        return DebridEpisodeFileRequest(season: season, episode: number, fileNameHint: name, fileSizeHint: size)
    }
}

enum DebridMovieFile {
    static let unavailable = DebridError.networkError("No playable video file was found in this source.")

    /// The largest video file. Some providers list files without sizes; then,
    /// and in any other tie, a file labelled as a sample or trailer loses to
    /// one that isn't, and listing order decides only what is left.
    static func preferred<File>(in files: [File], name: (File) -> String?, size: (File) -> Int64?) -> File? {
        files.compactMap { file -> (file: File, size: Int64, isExtra: Bool)? in
            guard let name = name(file)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  DownloadedMediaTypePolicy.allows(fileName: name) else { return nil }
            return (file, size(file) ?? 0, isLabelledExtra(name))
        }.max { $0.size != $1.size ? $0.size < $1.size : ($0.isExtra && !$1.isExtra) }?.file
    }

    static func isLabelledExtra(_ name: String) -> Bool {
        let base = ((name as NSString).lastPathComponent as NSString).deletingPathExtension.lowercased()
        return base.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).contains { $0 == "sample" || $0 == "trailer" }
    }
}

struct DebridEpisodeFileRequest: Sendable {
    let season: Int
    let episode: Int
    let fileNameHint: String?
    let fileSizeHint: Int64?

    func preferredFile<File>(
        in files: [File], name: (File) -> String?, size: (File) -> Int64?
    ) -> File? {
        let matches = files.compactMap { file -> (file: File, name: String?, claim: EpisodeTokenMatcher.FileClaim)? in
            let basename = Self.normalizedFileName(name(file))
            if let basename,
               Self.nonVideoExtensions.contains((basename as NSString).pathExtension) {
                return nil
            }
            let claim = claim(for: basename)
            return claim == .conflicts ? nil : (file, basename, claim)
        }
        func largest(_ files: [File]) -> File? {
            files.max { (size($0) ?? 0) < (size($1) ?? 0) }
        }
        if let hint = Self.normalizedFileName(fileNameHint) {
            let exact = matches.filter { $0.name == hint }.map(\.file)
            if let fileSizeHint, let file = exact.first(where: { size($0) == fileSizeHint }) {
                return file
            }
            if let file = largest(exact) { return file }
        }
        for claim: EpisodeTokenMatcher.FileClaim in [.standalone, .bundle] {
            if let file = largest(matches.filter { $0.claim == claim }.map(\.file)) { return file }
        }
        return files.count == 1 ? matches.first?.file : nil
    }

    func matchesDirectFile(named name: String) -> Bool {
        let basename = Self.normalizedFileName(name)
        guard let basename, !Self.nonVideoExtensions.contains((basename as NSString).pathExtension) else { return false }
        let claim = claim(for: basename)
        guard claim != .conflicts else { return false }
        if let hint = Self.normalizedFileName(fileNameHint) { return hint == basename }
        return claim == .standalone || claim == .bundle
    }

    private func claim(for basename: String?) -> EpisodeTokenMatcher.FileClaim {
        guard let basename else { return .unlabeled }
        return EpisodeTokenMatcher.fileClaim(title: basename, season: season, episode: episode,
                                             allowsEpisodeOnly: false)
    }

    private static func normalizedFileName(_ name: String?) -> String? {
        guard let name = name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else { return nil }
        return (name as NSString).lastPathComponent.lowercased()
    }

    private static let nonVideoExtensions = Set(SubtitleFormat.supportedFilenameExtensions)
        .union(["itt", "sub", "idx", "nfo", "txt", "sfv", "jpg", "jpeg", "png"])
}

/// A provider that can link a particular file without sharing a mutable
/// selection between playback requests for the same transfer.
protocol DebridScopedLinkProviding: DebridServiceProtocol {
    func getStreamURL(torrentId: String, selection: DebridLinkFileSelection) async throws -> StreamInfo
}

struct DebridReadyTransferReference: Equatable, Sendable {
    let service: DebridServiceType
    let torrentID: String
    let hash: String
    let fileName: String
    let sizeBytes: Int64?
    let fileID: Int?

    init?(context: StreamRecoveryContext) {
        guard context.effectiveResolutionAuthority == .localDebrid,
              let provider = context.resolvedDebridService.flatMap(DebridServiceType.init(rawValue:)),
              let id = context.torrentId, let name = context.resolvedFileName else { return nil }
        self.init(service: provider, torrentID: id, hash: context.infoHash,
                  fileName: name, sizeBytes: context.resolvedFileSizeBytes)
    }

    init?(service: DebridServiceType, torrentID: String, hash: String, fileName: String, sizeBytes: Int64?, fileID: Int? = nil) {
        guard service == .torBox || service == .realDebrid,
              (1...128).contains(torrentID.utf8.count),
              torrentID.utf8.allSatisfy({
                  (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95
              }),
              service != .torBox || (Int64(torrentID).map { $0 > 0 && String($0) == torrentID } ?? false),
              let hash = DebridHashValidator.normalizedInfoHash(hash),
              (1...1024).contains(fileName.utf8.count),
              !fileName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              fileName != "Unknown", fileName.rangeOfCharacter(from: .controlCharacters) == nil,
              sizeBytes.map({ $0 > 0 }) ?? true, fileID.map({ $0 >= 0 }) ?? true else { return nil }
        self.service = service
        self.torrentID = torrentID
        self.hash = hash
        self.fileName = fileName
        self.sizeBytes = sizeBytes
        self.fileID = fileID
    }

    func matches(fileName name: String?, size: Int64?) -> Bool {
        name == fileName && (sizeBytes == nil || size == sizeBytes)
    }

    func matchesHash(_ hash: String?) -> Bool {
        hash.flatMap(DebridHashValidator.normalizedInfoHash) == self.hash
    }

    static let unavailable = DebridError.fileNotReady("The exact saved source is no longer available.")

    /// `unavailable`, after naming the check that failed in the playback
    /// trace. Reasons are fixed words and counts: no link, token or file name.
    static func unavailable(because reason: String) -> DebridError {
        PlaybackTrace.emit("ready link unavailable: \(PlaybackTrace.words(reason))")
        return unavailable
    }
}

extension DebridServiceProtocol {
    func addMagnet(hash: String, magnetURI: String?) async throws -> String {
        try await addMagnet(hash: hash)
    }

    func selectMatchingEpisodeFile(
        torrentId: String,
        seasonNumber: Int,
        episodeNumber: Int,
        resolvedFileNameHint: String?,
        resolvedFileSizeHint: Int64?
    ) async throws -> Bool {
        let _ = torrentId
        let _ = seasonNumber
        let _ = episodeNumber
        let _ = resolvedFileNameHint
        let _ = resolvedFileSizeHint
        return false
    }

    func cleanupRemoteTransfer(torrentId: String) async throws {
        let _ = torrentId
    }
}

enum DebridStreamMetadata {
    static func quality(from candidates: [String?]) -> VideoQuality {
        firstNonDefault(in: candidates, defaultValue: .unknown, parse: VideoQuality.parse(from:))
    }

    static func codec(from candidates: [String?]) -> VideoCodec {
        firstNonDefault(in: candidates, defaultValue: .unknown, parse: VideoCodec.parse(from:))
    }

    static func audio(from candidates: [String?]) -> AudioFormat {
        firstNonDefault(in: candidates, defaultValue: .unknown, parse: AudioFormat.parse(from:))
    }

    static func source(from candidates: [String?]) -> SourceType {
        firstNonDefault(in: candidates, defaultValue: .unknown, parse: SourceType.parse(from:))
    }

    static func hdr(from candidates: [String?]) -> HDRFormat {
        firstNonDefault(in: candidates, defaultValue: .sdr, parse: HDRFormat.parse(from:))
    }

    private static func firstNonDefault<T: Equatable>(
        in candidates: [String?],
        defaultValue: T,
        parse: (String) -> T
    ) -> T {
        for candidate in candidates {
            guard let candidate = candidate?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !candidate.isEmpty else {
                continue
            }
            let parsed = parse(candidate)
            if parsed != defaultValue {
                return parsed
            }
        }
        return defaultValue
    }
}

enum DebridMagnetInput {
    static func preferredMagnetURI(hash: String, suppliedMagnetURI: String?) throws -> String {
        let normalizedHash = try DebridHashValidator.validatedInfoHash(hash)
        // Indexer magnet metadata is data, not network authority. Even when one
        // `xt` matches the selected hash, the remaining query can carry another
        // btih or tracker/source parameters (`tr`, `ws`, `xs`, `as`) that instruct
        // the user's debrid backend to contact an unrelated target. Reconstruct
        // the provider request exclusively from the already validated hash.
        _ = suppliedMagnetURI
        return bareMagnetURI(for: normalizedHash)
    }

    static func bareMagnetURI(for normalizedHash: String) -> String {
        "magnet:?xt=urn:btih:\(normalizedHash)"
    }
}

enum DebridHashValidator {
    private static let hexCharacters = CharacterSet(charactersIn: "0123456789abcdefABCDEF")

    static func normalizedInfoHash(_ hash: String) -> String? {
        let trimmed = hash.trimmingCharacters(in: .whitespacesAndNewlines)

        // BitTorrent v1 info-hashes are sometimes published in 32-character RFC 4648
        // base32 form (some Torznab/indexer feeds emit `urn:btih:` this way). Decode
        // to the canonical 40-char hex so these torrents aren't rejected as invalid —
        // and so a supplied magnet that uses a base32 btih still matches the requested
        // hash and keeps its tracker list instead of being rebuilt as a bare magnet.
        if trimmed.count == 32, let hex = hexFromBase32(trimmed) {
            return hex
        }

        guard trimmed.count == 40 || trimmed.count == 64 else {
            return nil
        }

        guard trimmed.unicodeScalars.allSatisfy({ hexCharacters.contains($0) }) else {
            return nil
        }

        return trimmed.lowercased()
    }

    /// Decodes a 32-character RFC 4648 base32 string (the canonical encoding of a
    /// 20-byte BitTorrent v1 info-hash) to its 40-character lowercase hex form.
    /// Returns nil if the input is not exactly 32 valid base32 characters.
    private static func hexFromBase32(_ input: String) -> String? {
        var bytes: [UInt8] = []
        bytes.reserveCapacity(20)
        var accumulator = 0
        var bitsPending = 0

        for scalar in input.unicodeScalars {
            guard let value = base32Value(scalar) else { return nil }
            accumulator = (accumulator << 5) | value
            bitsPending += 5
            if bitsPending >= 8 {
                bitsPending -= 8
                bytes.append(UInt8((accumulator >> bitsPending) & 0xFF))
                accumulator &= (1 << bitsPending) - 1
            }
        }

        // A valid info-hash is exactly 20 bytes; the 32-char input leaves no
        // partial-byte remainder (32 × 5 = 160 bits = 20 bytes).
        guard bytes.count == 20 else { return nil }
        return bytes.map { String(format: "%02x", $0) }.joined()
    }

    private static func base32Value(_ scalar: Unicode.Scalar) -> Int? {
        switch scalar {
        case "A"..."Z": return Int(scalar.value - Unicode.Scalar("A").value)
        case "a"..."z": return Int(scalar.value - Unicode.Scalar("a").value)
        case "2"..."7": return Int(scalar.value - Unicode.Scalar("2").value) + 26
        default: return nil
        }
    }

    static func validatedInfoHash(_ hash: String) throws -> String {
        guard let normalized = normalizedInfoHash(hash) else {
            throw DebridError.invalidHash(hash)
        }
        return normalized
    }
}

enum DebridError: LocalizedError, Equatable, Sendable {
    case unauthorized
    case notPremium
    case invalidHash(String)
    case torrentNotFound(String)
    /// The provider's file list doesn't pair one file with one link.
    case fileUnmatched
    case fileNotReady(String)
    case rateLimited
    case unavailableForLegalReasons(String)
    case httpError(Int, String)
    case networkError(String)
    case timeout
    /// The version holds no single file for the chosen episode (batch 51).
    /// Not a network failure and not an outage: this version can't play this
    /// episode, so offer the other versions instead of retrying it.
    case noEpisodeFile(service: String?)

    var errorDescription: String? {
        switch self {
        case .unauthorized: return "Invalid or expired API token"
        case .notPremium: return "Premium account required"
        // The value stays out of the sentence: a person can't use it, and the
        // display sanitiser would show it as "REDACTED" (batch 53).
        case .invalidHash: return "This version’s identifier isn’t valid."
        case .torrentNotFound: return "This version is no longer on your debrid service."
        case .fileUnmatched: return "The provider’s file list doesn’t match one file."
        case .fileNotReady(let msg): return "File not ready: \(msg)"
        case .rateLimited: return "Rate limited. Try again shortly."
        case .unavailableForLegalReasons: return "Unavailable for legal or regional reasons (HTTP 451)."
        case .httpError(let code, _): return "The provider request failed (HTTP \(code)). Please try again."
        case .networkError(let msg): return "Network error: \(msg)"
        case .timeout: return "Request timed out"
        case .noEpisodeFile(let service):
            let sentence = "tell which file in this version is the episode you chose. Try another version."
            return service.map { "\($0) couldn’t \(sentence)" } ?? "Couldn’t \(sentence)"
        }
    }
}

enum DebridRemoteStreamURLPolicy {
    static func validatedURL(from rawValue: String, errorMessage: String) throws -> URL {
        guard let normalized = TorrentResult.normalizedDirectStreamURLString(rawValue),
              let url = URL(string: normalized) else {
            throw DebridError.networkError(errorMessage)
        }
        return url
    }

    static func validatedURL(_ url: URL, errorMessage: String) throws -> URL {
        try validatedURL(from: url.absoluteString, errorMessage: errorMessage)
    }
}

enum DebridHTTPExecutor {
    enum Delivery {
        case standard
        // A user confirmation authorizes a single request to this endpoint,
        // not a retry or a redirected mutation.
        case confirmedMutation
    }

    private static let initialBackoffNanoseconds: UInt64 = 250_000_000
    private static let maximumBackoffNanoseconds: UInt64 = 5_000_000_000
    private static let maximumRetryAfterNanoseconds: UInt64 = 60_000_000_000
    private static let maxAttempts = 4
    private static let retryableStatusCodes: Set<Int> = [408, 425, 429, 500, 502, 503, 504]
    private static let retryableTransportErrorCodes: Set<URLError.Code> = [
        .timedOut,
        .cannotConnectToHost,
        .cannotFindHost,
        .dnsLookupFailed,
        .networkConnectionLost,
        .notConnectedToInternet,
        .resourceUnavailable
    ]
    private static let idempotentHTTPMethods: Set<String> = [
        "GET", "HEAD", "OPTIONS", "TRACE", "PUT", "DELETE"
    ]

    static func data(
        for request: URLRequest,
        session: URLSession,
        delivery: Delivery = .standard
    ) async throws -> (Data, HTTPURLResponse) {
        try await dataWithRetry(for: request, session: session, delivery: delivery, attempt: 0)
    }

    private static func dataWithRetry(
        for request: URLRequest,
        session: URLSession,
        delivery: Delivery,
        attempt: Int
    ) async throws -> (Data, HTTPURLResponse) {
        let permitsAutomaticReplay = delivery == .standard && permitsAutomaticReplay(of: request)
        let data: Data
        let response: URLResponse
        do {
            try Task.checkCancellation()
            (data, response) = try await BoundedHTTPResponseLoader.data(
                for: request,
                session: session,
                redirectPolicy: delivery == .confirmedMutation ? .never : .sameOrigin,
                isolatesSensitiveRequest: true,
                maximumBytes: HTTPResponseBudget.debridProvider
            )
            try Task.checkCancellation()
        } catch is CancellationError {
            throw CancellationError()
        } catch is BoundedHTTPResponseError {
            throw DebridError.networkError("Provider response exceeded the local response-size budget.")
        } catch let urlError as URLError
            where permitsAutomaticReplay && shouldRetry(urlError: urlError) {
            guard attempt < maxAttempts - 1 else {
                throw mapTransportError(urlError)
            }

            try await Task.sleep(
                nanoseconds: retryDelayNanoseconds(from: nil, attempt: attempt)
            )
            return try await dataWithRetry(for: request, session: session, delivery: delivery, attempt: attempt + 1)
        } catch let urlError as URLError {
            if urlError.code == .cancelled {
                throw CancellationError()
            }
            throw mapTransportError(urlError)
        } catch {
            throw DebridError.networkError(error.localizedDescription)
        }

        guard let httpResponse = response as? HTTPURLResponse else {
            throw DebridError.networkError("Invalid response")
        }

        guard retryableStatusCodes.contains(httpResponse.statusCode) else {
            return (data, httpResponse)
        }

        // A POST/PATCH can have committed before its response was lost or a
        // retryable status was returned. Replaying it here would create a second
        // torrent/transfer with no provider-issued idempotency contract and no
        // identifier for cleaning up the ambiguous first commit. Let the owning
        // service surface the original response instead.
        guard permitsAutomaticReplay else {
            return (data, httpResponse)
        }

        guard attempt < maxAttempts - 1 else {
            if httpResponse.statusCode == 429 {
                throw DebridError.rateLimited
            }
            return (data, httpResponse)
        }

        let retryAfterNanoseconds = retryDelayNanoseconds(
            from: httpResponse.value(forHTTPHeaderField: "Retry-After"),
            attempt: attempt
        )
        try await Task.sleep(nanoseconds: retryAfterNanoseconds)
        return try await dataWithRetry(for: request, session: session, delivery: delivery, attempt: attempt + 1)
    }

    private static func retryDelayNanoseconds(from retryAfter: String?, attempt: Int) -> UInt64 {
        let exponentialDelay = min(
            maximumBackoffNanoseconds,
            initialBackoffNanoseconds * UInt64(1 << min(attempt, 5))
        )

        guard let retryAfter else {
            return exponentialDelay
        }

        let trimmed = retryAfter.trimmingCharacters(in: .whitespacesAndNewlines)
        if let retryAfterSeconds = TimeInterval(trimmed), retryAfterSeconds > 0 {
            // Cap in Double space BEFORE converting — a hostile `Retry-After: 1e12` makes
            // UInt64(1e21) trap before the min() clamp can run.
            let cappedSeconds = min(retryAfterSeconds, Double(maximumRetryAfterNanoseconds) / 1_000_000_000)
            let retryAfterDelay = UInt64((cappedSeconds * 1_000_000_000).rounded())
            return min(maximumRetryAfterNanoseconds, max(exponentialDelay, retryAfterDelay))
        }

        guard let retryAfterDate = RetryHeaderDateParser.date(from: trimmed) else {
            return exponentialDelay
        }

        let retryAfterSeconds = retryAfterDate.timeIntervalSinceNow
        guard retryAfterSeconds > 0 else {
            return exponentialDelay
        }

        // Cap in Double space BEFORE converting (a far-future date would overflow UInt64).
        let cappedSeconds = min(retryAfterSeconds, Double(maximumRetryAfterNanoseconds) / 1_000_000_000)
        let retryAfterDelay = UInt64((cappedSeconds * 1_000_000_000).rounded())
        return min(maximumRetryAfterNanoseconds, max(exponentialDelay, retryAfterDelay))
    }

    private static func shouldRetry(urlError: URLError) -> Bool {
        retryableTransportErrorCodes.contains(urlError.code)
    }

    private static func permitsAutomaticReplay(of request: URLRequest) -> Bool {
        let method = (request.httpMethod ?? "GET").uppercased()
        return idempotentHTTPMethods.contains(method)
    }

    private static func mapTransportError(_ error: URLError) -> DebridError {
        if error.code == .timedOut {
            return .timeout
        }
        if error.code == .networkConnectionLost {
            return .networkError("network connection was lost")
        }
        return .networkError(error.localizedDescription)
    }
}

private enum RetryHeaderDateParser {
    private static let formatters: [DateFormatter] = {
        let formatter1 = DateFormatter()
        formatter1.locale = Locale(identifier: "en_US_POSIX")
        formatter1.timeZone = TimeZone(secondsFromGMT: 0)
        formatter1.dateFormat = "EEE',' dd MMM yyyy HH':'mm':'ss zzz"

        let formatter2 = DateFormatter()
        formatter2.locale = Locale(identifier: "en_US_POSIX")
        formatter2.timeZone = TimeZone(secondsFromGMT: 0)
        formatter2.dateFormat = "EEEE',' dd-MMM-yy HH':'mm':'ss zzz"

        let formatter3 = DateFormatter()
        formatter3.locale = Locale(identifier: "en_US_POSIX")
        formatter3.timeZone = TimeZone(secondsFromGMT: 0)
        formatter3.dateFormat = "EEE MMM d HH':'mm':'ss yyyy"

        return [formatter1, formatter2, formatter3]
    }()

    static func date(from value: String) -> Date? {
        for formatter in formatters {
            if let date = formatter.date(from: value) {
                return date
            }
        }
        return nil
    }
}
