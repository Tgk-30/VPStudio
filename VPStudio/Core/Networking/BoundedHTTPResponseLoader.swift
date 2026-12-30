import Foundation

enum BoundedHTTPResponseError: LocalizedError, Equatable {
    case responseTooLarge(limitBytes: Int, receivedBytes: Int)
    case declaredResponseTooLarge(limitBytes: Int, declaredBytes: Int64)
    case blockedRedirect
    case blockedFinalResponse
    case incompleteNDJSONFrame

    var errorDescription: String? {
        switch self {
        case .responseTooLarge(let limitBytes, let receivedBytes):
            return "HTTP response exceeded the \(limitBytes)-byte budget after receiving \(receivedBytes) bytes."
        case .declaredResponseTooLarge(let limitBytes, let declaredBytes):
            return "HTTP response declared \(declaredBytes) bytes, which exceeds the \(limitBytes)-byte budget."
        case .blockedRedirect:
            return "HTTP redirect was blocked because it changed the approved origin."
        case .blockedFinalResponse:
            return "HTTP response was blocked because its final origin was not approved."
        case .incompleteNDJSONFrame:
            return "The response ended in the middle of a JSON record."
        }
    }
}

enum HTTPResponseBudget {
    static let metadataProvider = 2 * 1024 * 1024
    static let indexer = 5 * 1024 * 1024
    static let subtitleMetadata = 2 * 1024 * 1024
    static let debridProvider = 2 * 1024 * 1024
    static let aiProvider = 6 * 1024 * 1024
    static let modelRevisionMetadata = 256 * 1024
    static let syncProvider = 2 * 1024 * 1024
    static let artwork = 12 * 1024 * 1024
}

/// A transport-level origin check for fixed provider APIs and approved artwork
/// hosts. Scheme, normalized host, and effective port all belong to the origin;
/// paths may change so ordinary same-provider canonical redirects keep working.
enum HTTPRedirectPolicy: Sendable, Equatable {
    case sameOrigin
    case never

    func permits(initialURL: URL, destinationURL: URL) -> Bool {
        switch self {
        case .never:
            return initialURL == destinationURL
        case .sameOrigin:
            guard let initialOrigin = HTTPOrigin(url: initialURL),
                  let destinationOrigin = HTTPOrigin(url: destinationURL) else {
                return false
            }
            return initialOrigin == destinationOrigin
        }
    }
}

private struct HTTPOrigin: Equatable, Sendable {
    let scheme: String
    let host: String
    let port: Int

    init?(url: URL) {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let scheme = components.scheme?.lowercased(),
              let rawHost = components.host,
              !rawHost.isEmpty else {
            return nil
        }

        let host = rawHost
            .trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
            .trimmingCharacters(in: CharacterSet(charactersIn: "."))
            .lowercased()
        guard !host.isEmpty else { return nil }

        let effectivePort: Int
        if let explicitPort = components.port {
            effectivePort = explicitPort
        } else if scheme == "https" {
            effectivePort = 443
        } else if scheme == "http" {
            effectivePort = 80
        } else {
            return nil
        }

        self.scheme = scheme
        self.host = host
        self.port = effectivePort
    }
}

/// Marks a credentialed or privacy-sensitive request as non-cacheable even
/// when a caller injects `URLSession.shared` for compatibility or testing.
enum HTTPSensitiveRequestPolicy {
    static func isolated(_ request: URLRequest) -> URLRequest {
        var isolated = request
        isolated.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        isolated.httpShouldHandleCookies = false
        isolated.setValue("no-store", forHTTPHeaderField: "Cache-Control")
        isolated.setValue("no-cache", forHTTPHeaderField: "Pragma")
        return isolated
    }
}

final class SameOriginRedirectGuard: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let initialURL: URL
    private let policy: HTTPRedirectPolicy
    private let lock = NSLock()
    private var didBlock = false

    init(initialURL: URL, policy: HTTPRedirectPolicy) {
        self.initialURL = initialURL
        self.policy = policy
    }

    var blockedRedirect: Bool {
        lock.lock()
        defer { lock.unlock() }
        return didBlock
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        guard policy != .never, let destinationURL = request.url,
              policy.permits(initialURL: initialURL, destinationURL: destinationURL) else {
            lock.lock()
            didBlock = true
            lock.unlock()
            completionHandler(nil)
            return
        }
        completionHandler(request)
    }
}

enum BoundedHTTPResponseLoader {
    // Approachable concurrency otherwise keeps this byte loop on the caller's
    // actor. UI callers must not assemble multi-megabyte responses there.
    @concurrent
    static func data(
        for request: URLRequest,
        session: URLSession,
        delegate: (any URLSessionTaskDelegate)? = nil,
        redirectPolicy: HTTPRedirectPolicy? = nil,
        isolatesSensitiveRequest: Bool = false,
        maximumBytes: Int,
        onNDJSONFrame: (@Sendable (Data) async throws -> Void)? = nil
    ) async throws -> (Data, URLResponse) {
        let effectiveRequest = isolatesSensitiveRequest
            ? HTTPSensitiveRequestPolicy.isolated(request)
            : request
        let redirectGuard: SameOriginRedirectGuard?
        if let redirectPolicy, let initialURL = effectiveRequest.url {
            redirectGuard = SameOriginRedirectGuard(initialURL: initialURL, policy: redirectPolicy)
        } else {
            redirectGuard = nil
        }

        // A policy guard must own the redirect callback. Existing specialized
        // delegates remain supported for callers that do not request this guard.
        let effectiveDelegate: (any URLSessionTaskDelegate)?
        if let redirectGuard {
            effectiveDelegate = redirectGuard
        } else {
            effectiveDelegate = delegate
        }
        let (bytes, response) = try await session.bytes(for: effectiveRequest, delegate: effectiveDelegate)
        var drained = false
        defer { if !drained { bytes.task.cancel() } }
        if redirectGuard?.blockedRedirect == true {
            throw BoundedHTTPResponseError.blockedRedirect
        }
        if let redirectPolicy,
           let initialURL = effectiveRequest.url,
           let finalURL = response.url,
           !redirectPolicy.permits(initialURL: initialURL, destinationURL: finalURL) {
            throw BoundedHTTPResponseError.blockedFinalResponse
        }
        if response.expectedContentLength > Int64(maximumBytes) {
            throw BoundedHTTPResponseError.declaredResponseTooLarge(
                limitBytes: maximumBytes,
                declaredBytes: response.expectedContentLength
            )
        }

        var data = Data()
        let frameHandler = (response as? HTTPURLResponse)?.statusCode == 200
            && response.mimeType?.lowercased() == "application/x-ndjson" ? onNDJSONFrame : nil
        var receivedBytes = 0
        #if DEBUG && targetEnvironment(simulator)
        let drainProbe = HTTPBodyDrainDiagnostics.begin()
        defer { HTTPBodyDrainDiagnostics.finish(drainProbe, receivedBytes: receivedBytes) }
        #endif
        data.reserveCapacity(min(maximumBytes, max(0, Int(response.expectedContentLength))))

        try Task.checkCancellation()
        for try await byte in bytes {
            receivedBytes += 1
            if receivedBytes > maximumBytes {
                throw BoundedHTTPResponseError.responseTooLarge(
                    limitBytes: maximumBytes,
                    receivedBytes: receivedBytes
                )
            }
            if receivedBytes.isMultiple(of: 16 * 1_024) {
                try Task.checkCancellation()
            }
            if let frameHandler, byte == 0x0A {
                if !data.isEmpty, data.count != 1 || data.first != 0x0D {
                    try Task.checkCancellation()
                    try await frameHandler(data)
                }
                data.removeAll(keepingCapacity: true)
            } else {
                data.append(byte)
            }
        }
        try Task.checkCancellation()
        drained = true
        if frameHandler != nil, !data.isEmpty { throw BoundedHTTPResponseError.incompleteNDJSONFrame }
        return (data, response)
    }

    @concurrent
    static func data(
        from url: URL,
        session: URLSession,
        redirectPolicy: HTTPRedirectPolicy? = nil,
        isolatesSensitiveRequest: Bool = false,
        maximumBytes: Int
    ) async throws -> (Data, URLResponse) {
        try await data(
            for: URLRequest(url: url),
            session: session,
            redirectPolicy: redirectPolicy,
            isolatesSensitiveRequest: isolatesSensitiveRequest,
            maximumBytes: maximumBytes
        )
    }
}
