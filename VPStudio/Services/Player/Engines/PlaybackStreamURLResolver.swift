import Foundation

enum PlaybackStreamURLResolverError: LocalizedError, Equatable {
    case blockedRedirect(URL?)
    case blockedFinalURL(URL?)
    case badHTTPStatus(Int)
    case nonMediaContentType(String)
    case nonMediaPayload
    case emptyMediaResponse
    case missingHTTPResponse

    var errorDescription: String? {
        switch self {
        case .blockedRedirect(let url):
            return "Playback redirect was blocked because the destination is not a public HTTP(S) stream URL: \(Self.redactedURLDescription(url))."
        case .blockedFinalURL(let url):
            return "Playback response was blocked because the final destination is not a public HTTP(S) stream URL: \(Self.redactedURLDescription(url))."
        case .badHTTPStatus(let statusCode):
            return "Playback URL preflight failed with HTTP \(statusCode)."
        case .nonMediaContentType(let contentType):
            return "Playback URL returned non-media content (\(contentType))."
        case .nonMediaPayload:
            return "Playback URL returned a text, HTML, or JSON payload instead of media."
        case .emptyMediaResponse:
            return "Playback URL returned no media bytes."
        case .missingHTTPResponse:
            return "Playback URL preflight did not return a valid HTTP response."
        }
    }

    private static func redactedURLDescription(_ url: URL?) -> String {
        guard let url else { return "unknown" }
        return IndexerLogSanitizer.redactedURL(url)
    }
}

private struct PlaybackStreamResolutionKey: Hashable, Sendable {
    let url: String
    let debridService: String
    let headers: String

    init(stream: StreamInfo) {
        url = stream.streamURL.absoluteString
        debridService = stream.debridService
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        headers = PlayerStreamURLPolicy.sanitizedPlaybackRequestHeaders(stream.requestHeaders)
            .sorted { lhs, rhs in
                lhs.key.localizedCaseInsensitiveCompare(rhs.key) == .orderedAscending
            }
            .map { "\($0.key):\($0.value)" }
            .joined(separator: "\n")
    }
}

/// Short-lived, completed-result cache shared by the fallback engines. Only the
/// resolved URL is cached; every caller's codec/container/audio/file-name hints
/// stay on its original `StreamInfo` value.
actor PlaybackStreamResolutionSession {
    private struct Entry: Sendable {
        let resolvedURL: URL
        let expiresAt: Date
    }

    private let timeToLive: TimeInterval
    private let maximumEntries: Int
    private var entries: [PlaybackStreamResolutionKey: Entry] = [:]

    init(timeToLive: TimeInterval = 120, maximumEntries: Int = 128) {
        self.timeToLive = max(1, timeToLive)
        self.maximumEntries = max(1, maximumEntries)
    }

    fileprivate func cachedURL(for key: PlaybackStreamResolutionKey, now: Date = Date()) -> URL? {
        removeExpiredEntries(now: now)
        guard let entry = entries[key] else { return nil }
        return entry.resolvedURL
    }

    fileprivate func store(_ url: URL, for key: PlaybackStreamResolutionKey, now: Date = Date()) {
        removeExpiredEntries(now: now)
        entries[key] = Entry(
            resolvedURL: url,
            expiresAt: now.addingTimeInterval(timeToLive)
        )
        if entries.count > maximumEntries,
           let oldestKey = entries
            .filter({ $0.key != key })
            .min(by: { $0.value.expiresAt < $1.value.expiresAt })?.key {
            entries.removeValue(forKey: oldestKey)
        }
    }

    func removeAll() {
        entries.removeAll(keepingCapacity: false)
    }

    private func removeExpiredEntries(now: Date) {
        entries = entries.filter { $0.value.expiresAt > now }
    }
}

enum PlaybackProbeResponsePolicy {
    static func rejectedContentType(_ rawValue: String?) -> String? {
        let value = normalizedContentType(rawValue)
        guard !value.isEmpty else { return nil }

        // Some HLS origins incorrectly label an otherwise valid #EXTM3U
        // playlist as text/plain. Defer that one ambiguous MIME to bounded body
        // signature inspection; every other text response remains a hard reject.
        if (value.hasPrefix("text/") && value != "text/plain")
            || value == "application/json"
            || value.hasSuffix("+json")
            || value == "application/xml"
            || value.hasSuffix("+xml")
            || value == "application/problem+json" {
            return value
        }
        return nil
    }

    static func requiresRecognizedMediaPrefix(_ rawValue: String?) -> Bool {
        normalizedContentType(rawValue) == "text/plain"
    }

    static func isNonMediaPayload(_ data: Data) -> Bool {
        let trimmed = payloadWithoutLeadingWhitespaceOrBOM(data)
        guard let first = trimmed.first else { return false }
        if first == 0x3C // < (HTML/XML)
            || first == 0x7B // { (JSON object)
            || first == 0x5B { // [ (JSON array)
            return true
        }

        guard let text = String(data: trimmed.prefix(96), encoding: .utf8)?
            .lowercased() else {
            return false
        }
        return text.hasPrefix("access denied")
            || text.hasPrefix("forbidden")
            || text.hasPrefix("unauthorized")
            || text.hasPrefix("not found")
            || text.hasPrefix("error:")
    }

    /// A full, printable response with no known media signature is almost
    /// certainly an authentication/error document. During streaming reads this
    /// returns false until enough bytes arrive, preventing a first one-byte
    /// callback (for example just "A" from "Access denied") from being accepted.
    static func isLikelyTextPayload(_ data: Data) -> Bool {
        let trimmed = payloadWithoutLeadingWhitespaceOrBOM(data)
        guard !trimmed.isEmpty else { return false }
        return trimmed.allSatisfy { byte in
            byte == 0x09 || byte == 0x0A || byte == 0x0D || byte == 0x20
                || (0x21...0x7E).contains(byte)
        }
    }

    static func hasRecognizedMediaPrefix(_ data: Data) -> Bool {
        let bytes = Array(payloadWithoutLeadingWhitespaceOrBOM(data).prefix(16))
        guard !bytes.isEmpty else { return false }

        let startsWith: ([UInt8]) -> Bool = { signature in
            bytes.count >= signature.count && Array(bytes.prefix(signature.count)) == signature
        }

        if startsWith([0x1A, 0x45, 0xDF, 0xA3]) // Matroska/WebM EBML
            || startsWith(Array("OggS".utf8))
            || startsWith(Array("fLaC".utf8))
            || startsWith(Array("FLV".utf8))
            || startsWith(Array("RIFF".utf8))
            || startsWith(Array("ID3".utf8))
            || startsWith(Array("#EXTM3U".utf8)) {
            return true
        }

        // ISO BMFF/MP4 stores the box kind after its four-byte length.
        return bytes.count >= 8 && Array(bytes[4..<8]) == Array("ftyp".utf8)
    }

    static func explicitlyMediaContentType(_ rawValue: String?) -> Bool {
        let value = normalizedContentType(rawValue)
        return value.hasPrefix("video/")
            || value.hasPrefix("audio/")
            || value == "application/vnd.apple.mpegurl"
            || value == "application/x-mpegurl"
    }

    static func hasSufficientMediaEvidence(
        _ data: Data,
        statusCode: Int?,
        hasExplicitMediaType: Bool,
        isComplete: Bool = false
    ) -> Bool {
        guard !payloadWithoutLeadingWhitespaceOrBOM(data).isEmpty,
              !isNonMediaPayload(data) else {
            return false
        }
        if hasRecognizedMediaPrefix(data) || !isLikelyTextPayload(data) {
            return true
        }
        // Status/MIME validates an otherwise ambiguous printable payload only
        // after the response (or bounded prefix inspection) completes. This
        // prevents a first one-byte "A" or whitespace callback from an eventual
        // "Access denied" document from winning the race.
        return isComplete && (statusCode == 206 || hasExplicitMediaType)
    }

    private static func payloadWithoutLeadingWhitespaceOrBOM(_ data: Data) -> Data.SubSequence {
        var bytes = data[data.startIndex...]
        if bytes.starts(with: [0xEF, 0xBB, 0xBF]) {
            bytes = bytes.dropFirst(3)
        }
        return bytes.drop { byte in
            byte == 0x09 || byte == 0x0A || byte == 0x0D || byte == 0x20
        }
    }

    private static func normalizedContentType(_ rawValue: String?) -> String {
        guard let rawValue else { return "" }
        return rawValue
            .split(separator: ";", maxSplits: 1)
            .first?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased() ?? ""
    }
}

enum PlaybackStreamURLResolver {
    private static let requestTimeout: TimeInterval = 3
    private static let resourceTimeout: TimeInterval = 5
    private static let sharedSession = PlaybackStreamResolutionSession()

    static func resolve(_ stream: StreamInfo) async throws -> StreamInfo {
        try await resolve(
            stream,
            configuration: defaultConfiguration(),
            resolutionSession: sharedSession
        )
    }

    static func resolve(
        _ stream: StreamInfo,
        configuration: URLSessionConfiguration,
        lookup: @escaping PublicNetworkHostResolver.NumericAddressLookup = PublicNetworkHostResolver.systemNumericAddresses
    ) async throws -> StreamInfo {
        try await resolveUncached(stream, configuration: configuration, lookup: lookup)
    }

    static func resolve(
        _ stream: StreamInfo,
        configuration: URLSessionConfiguration,
        resolutionSession: PlaybackStreamResolutionSession
    ) async throws -> StreamInfo {
        try Task.checkCancellation()
        if stream.sourceInput != nil { return stream }
        guard !StreamInfo.isSourcePlaceholder(stream.streamURL) else { throw NativeSourceFailure.blocked }
        let key = PlaybackStreamResolutionKey(stream: stream)
        if let cachedURL = await resolutionSession.cachedURL(for: key) {
            try Task.checkCancellation()
            return stream.withStreamURL(cachedURL)
        }

        let resolved = try await resolveUncached(stream, configuration: configuration)
        try Task.checkCancellation()
        await resolutionSession.store(resolved.streamURL, for: key)
        return resolved
    }

    // System address lookup is synchronous. Do not inherit the player actor
    // while validating the initial and final destinations.
    @concurrent
    private static func resolveUncached(
        _ stream: StreamInfo,
        configuration: URLSessionConfiguration,
        lookup: @escaping PublicNetworkHostResolver.NumericAddressLookup = PublicNetworkHostResolver.systemNumericAddresses
    ) async throws -> StreamInfo {
        try Task.checkCancellation()
        if stream.sourceInput != nil { return stream }
        guard !StreamInfo.isSourcePlaceholder(stream.streamURL) else { throw NativeSourceFailure.blocked }
        let permitsInitialDestination = PlayerStreamURLPolicy.isPlayable(stream)
            && PlayerStreamURLPolicy.permitsResolvedDestination(stream, lookup: lookup)
        try Task.checkCancellation()
        guard permitsInitialDestination else {
            throw PlayerEngineError.redactedInvalidStreamURL(stream.streamURL)
        }

        guard !stream.streamURL.isFileURL else {
            return stream
        }

        // TorBox already resolved this to a direct, validated CDN URL. The
        // redirect-following preflight below opens an extra HTTP connection to
        // that URL, and TorBox `/dld/` links cap concurrent connections per
        // token — so the preflight (run once per engine attempt) consumes the
        // link's only slot and makes the ACTUAL playback connection time out
        // ("Receive failed: Operation timed out"), stalling playback at 0:00.
        // The synchronous SSRF host check above already validated the URL. Keep
        // the no-preflight fast path restricted to TorBox-labeled direct playback
        // URL shapes. Host-only or odd-path URLs still run the redirect/final
        // response preflight below.
        if TorBoxPlaybackPolicy.canBypassNetworkPreflight(stream) {
            return stream
        }

        let delegate = PlaybackStreamURLResolutionDelegate(
            trustedServerOrigin: stream.isTrustedConfiguredServerURL ? stream.streamURL : nil,
            lookup: lookup
        )
        let session = URLSession(
            configuration: configured(configuration),
            delegate: delegate,
            delegateQueue: nil
        )
        defer { session.invalidateAndCancel() }

        var request = URLRequest(url: stream.streamURL)
        request.httpMethod = "GET"
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        request.timeoutInterval = requestTimeout
        for (name, value) in PlayerStreamURLPolicy.sanitizedPlaybackRequestHeaders(stream.requestHeaders) {
            request.setValue(value, forHTTPHeaderField: name)
        }
        // A one-byte response cannot distinguish a valid text/plain HLS
        // playlist from an error document. Keep the probe bounded while reading
        // enough of the prefix to validate #EXTM3U and binary media signatures.
        request.setValue("bytes=0-511", forHTTPHeaderField: "Range")

        let resolvedURL: URL
        do {
            resolvedURL = try await delegate.resolve(session: session, request: request)
            try Task.checkCancellation()
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError where error.code == .cancelled && Task.isCancelled {
            throw CancellationError()
        } catch {
            guard canFallBackToOriginalStream(after: error) else {
                throw error
            }
            return stream
        }
        let permitsFinalDestination = PlayerStreamURLPolicy.permitsFinalResponseURL(
            resolvedURL,
            trustedServerOrigin: stream.isTrustedConfiguredServerURL ? stream.streamURL : nil,
            lookup: lookup
        )
        try Task.checkCancellation()
        guard permitsFinalDestination else {
            throw PlaybackStreamURLResolverError.blockedFinalURL(resolvedURL)
        }

        return stream.withStreamURL(resolvedURL)
    }

    static func defaultConfiguration() -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        _ = configuration.gated(.streaming)
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = requestTimeout
        configuration.timeoutIntervalForResource = resourceTimeout
        return configuration
    }

    private static func configured(_ configuration: URLSessionConfiguration) -> URLSessionConfiguration {
        let copy = configuration.copy() as? URLSessionConfiguration ?? configuration
        copy.urlCache = nil
        copy.urlCredentialStorage = nil
        copy.httpCookieStorage = nil
        copy.httpShouldSetCookies = false
        copy.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        copy.waitsForConnectivity = false
        copy.timeoutIntervalForRequest = minPositive(copy.timeoutIntervalForRequest, requestTimeout)
        copy.timeoutIntervalForResource = minPositive(copy.timeoutIntervalForResource, resourceTimeout)
        return copy
    }

    private static func minPositive(_ current: TimeInterval, _ fallback: TimeInterval) -> TimeInterval {
        guard current > 0 else { return fallback }
        return min(current, fallback)
    }

    static func isTorBoxPlaybackURL(_ url: URL) -> Bool {
        TorBoxPlaybackPolicy.isKnownPlaybackURL(url)
    }

    private static func canFallBackToOriginalStream(after error: any Error) -> Bool {
        guard let resolverError = error as? PlaybackStreamURLResolverError else {
            return true
        }
        switch resolverError {
        case .blockedRedirect, .blockedFinalURL:
            return false
        case .badHTTPStatus(let statusCode):
            // A non-success status may be a Range-policy mismatch, so the
            // player can still try the original URL. A bodyless/unsupported 2xx
            // is definitive evidence that the endpoint is not playable.
            return !(200...299).contains(statusCode)
        case .nonMediaContentType, .nonMediaPayload, .emptyMediaResponse:
            return false
        case .missingHTTPResponse:
            return true
        }
    }
}

private final class PlaybackStreamURLResolutionDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let trustedServerOrigin: URL?
    private let lookup: PublicNetworkHostResolver.NumericAddressLookup
    private let lock = NSLock()
    private var continuation: CheckedContinuation<URL, any Error>?
    private weak var task: URLSessionDataTask?
    private var didFinish = false
    private var cancellationRequested = false
    private var blockedRedirectURL: URL?
    private var finalResponseURL: URL?
    private var finalResponseStatusCode: Int?
    private var responseHasExplicitMediaType = false
    private var responseRequiresRecognizedMediaPrefix = false
    private var payloadPrefix = Data()
    private static let maximumPayloadPrefixBytes = 512

    init(trustedServerOrigin: URL?, lookup: @escaping PublicNetworkHostResolver.NumericAddressLookup) {
        self.trustedServerOrigin = trustedServerOrigin
        self.lookup = lookup
        super.init()
    }

    func resolve(session: URLSession, request: URLRequest) async throws -> URL {
        try Task.checkCancellation()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let dataTask = session.dataTask(with: request)
                lock.lock()
                if cancellationRequested {
                    didFinish = true
                    lock.unlock()
                    continuation.resume(throwing: CancellationError())
                    dataTask.cancel()
                    return
                }
                self.continuation = continuation
                task = dataTask
                lock.unlock()
                dataTask.resume()
            }
        } onCancel: {
            self.cancel()
        }
    }

    private func cancel() {
        let continuation: CheckedContinuation<URL, any Error>?
        let dataTask: URLSessionDataTask?
        lock.lock()
        cancellationRequested = true
        if didFinish {
            lock.unlock()
            return
        }
        continuation = self.continuation
        dataTask = task
        if continuation != nil {
            didFinish = true
            self.continuation = nil
            task = nil
        }
        lock.unlock()

        dataTask?.cancel()
        continuation?.resume(throwing: CancellationError())
    }

    private func finish(returning url: URL) {
        let (continuation, dataTask) = takeContinuationAndTask()
        dataTask?.cancel()
        continuation?.resume(returning: url)
    }

    private func finish(throwing error: any Error) {
        let (continuation, dataTask) = takeContinuationAndTask()
        dataTask?.cancel()
        continuation?.resume(throwing: error)
    }

    private func takeContinuationAndTask() -> (
        CheckedContinuation<URL, any Error>?,
        URLSessionDataTask?
    ) {
        lock.lock()
        defer { lock.unlock() }
        guard !didFinish else { return (nil, nil) }
        didFinish = true
        let continuation = continuation
        self.continuation = nil
        let task = task
        self.task = nil
        return (continuation, task)
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        guard PlayerStreamURLPolicy.allowsRedirect(
            to: request,
            trustedServerOrigin: trustedServerOrigin,
            lookup: lookup
        ) else {
            lock.lock()
            blockedRedirectURL = request.url
            lock.unlock()
            completionHandler(nil)
            finish(throwing: PlaybackStreamURLResolverError.blockedRedirect(request.url))
            return
        }

        completionHandler(request)
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        guard let http = response as? HTTPURLResponse else {
            completionHandler(.cancel)
            finish(throwing: PlaybackStreamURLResolverError.missingHTTPResponse)
            return
        }

        guard PlayerStreamURLPolicy.permitsFinalResponseURL(
            http.url,
            trustedServerOrigin: trustedServerOrigin,
            lookup: lookup
        ) else {
            completionHandler(.cancel)
            finish(throwing: PlaybackStreamURLResolverError.blockedFinalURL(http.url))
            return
        }

        guard http.statusCode == 200 || http.statusCode == 206 else {
            completionHandler(.cancel)
            finish(throwing: PlaybackStreamURLResolverError.badHTTPStatus(http.statusCode))
            return
        }

        let contentType = http.value(forHTTPHeaderField: "Content-Type")
        if let rejectedContentType = PlaybackProbeResponsePolicy.rejectedContentType(contentType) {
            completionHandler(.cancel)
            finish(throwing: PlaybackStreamURLResolverError.nonMediaContentType(rejectedContentType))
            return
        }

        guard let finalURL = http.url else {
            completionHandler(.cancel)
            finish(throwing: PlaybackStreamURLResolverError.missingHTTPResponse)
            return
        }

        lock.lock()
        finalResponseURL = finalURL
        finalResponseStatusCode = http.statusCode
        responseHasExplicitMediaType = PlaybackProbeResponsePolicy.explicitlyMediaContentType(
            contentType
        )
        responseRequiresRecognizedMediaPrefix = PlaybackProbeResponsePolicy.requiresRecognizedMediaPrefix(
            contentType
        )
        lock.unlock()
        completionHandler(.allow)
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive data: Data
    ) {
        lock.lock()
        let remaining = max(0, Self.maximumPayloadPrefixBytes - payloadPrefix.count)
        if remaining > 0 {
            payloadPrefix.append(data.prefix(remaining))
        }
        let prefix = payloadPrefix
        let finalURL = finalResponseURL
        let statusCode = finalResponseStatusCode
        let hasExplicitMediaType = responseHasExplicitMediaType
        let requiresRecognizedPrefix = responseRequiresRecognizedMediaPrefix
        lock.unlock()

        if PlaybackProbeResponsePolicy.isNonMediaPayload(prefix) {
            finish(throwing: PlaybackStreamURLResolverError.nonMediaPayload)
            return
        }

        // A true partial response or explicit media MIME type needs only one
        // validated byte. For a generic HTTP 200, wait for a media signature or
        // binary byte so a chunked text error is not accepted from its first
        // one-character callback. The prefix cap bounds this inspection.
        let hasMediaEvidence = requiresRecognizedPrefix
            ? PlaybackProbeResponsePolicy.hasRecognizedMediaPrefix(prefix)
            : PlaybackProbeResponsePolicy.hasSufficientMediaEvidence(
                prefix,
                statusCode: statusCode,
                hasExplicitMediaType: hasExplicitMediaType
            )
        if !prefix.isEmpty, hasMediaEvidence, let finalURL {
            finish(returning: finalURL)
        } else if prefix.count >= Self.maximumPayloadPrefixBytes {
            let hasCompletedMediaEvidence = requiresRecognizedPrefix
                ? PlaybackProbeResponsePolicy.hasRecognizedMediaPrefix(prefix)
                : PlaybackProbeResponsePolicy.hasSufficientMediaEvidence(
                    prefix,
                    statusCode: statusCode,
                    hasExplicitMediaType: hasExplicitMediaType,
                    isComplete: true
                )
            if let finalURL, hasCompletedMediaEvidence {
                finish(returning: finalURL)
            } else {
                finish(throwing: PlaybackStreamURLResolverError.nonMediaPayload)
            }
        }
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didCompleteWithError error: (any Error)?
    ) {
        guard let error else {
            lock.lock()
            let finalURL = finalResponseURL
            let prefix = payloadPrefix
            let statusCode = finalResponseStatusCode
            let hasExplicitMediaType = responseHasExplicitMediaType
            let requiresRecognizedPrefix = responseRequiresRecognizedMediaPrefix
            lock.unlock()

            guard let finalURL else {
                finish(throwing: PlaybackStreamURLResolverError.missingHTTPResponse)
                return
            }
            guard !prefix.isEmpty else {
                finish(throwing: PlaybackStreamURLResolverError.emptyMediaResponse)
                return
            }
            if PlaybackProbeResponsePolicy.isNonMediaPayload(prefix) {
                finish(throwing: PlaybackStreamURLResolverError.nonMediaPayload)
            } else {
                let hasCompletedMediaEvidence = requiresRecognizedPrefix
                    ? PlaybackProbeResponsePolicy.hasRecognizedMediaPrefix(prefix)
                    : PlaybackProbeResponsePolicy.hasSufficientMediaEvidence(
                        prefix,
                        statusCode: statusCode,
                        hasExplicitMediaType: hasExplicitMediaType,
                        isComplete: true
                    )
                if hasCompletedMediaEvidence {
                    finish(returning: finalURL)
                } else {
                    finish(throwing: PlaybackStreamURLResolverError.nonMediaPayload)
                }
            }
            return
        }

        lock.lock()
        let blockedRedirectURL = blockedRedirectURL
        lock.unlock()

        if let urlError = error as? URLError,
           urlError.code == .cancelled,
           blockedRedirectURL == nil {
            return
        }

        if let blockedRedirectURL {
            finish(throwing: PlaybackStreamURLResolverError.blockedRedirect(blockedRedirectURL))
        } else {
            finish(throwing: error)
        }
    }
}
