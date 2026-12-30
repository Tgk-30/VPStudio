import Foundation

/// Only the caller's explicit server setting creates an origin. Values from
/// directory listings can identify a path under it, never another destination.
struct SourceOrigin: Sendable {
    let base: URL

    init(_ address: String) throws {
        guard address.utf8.count <= 2048, !address.contains("\\"),
              address.rangeOfCharacter(from: .controlCharacters) == nil,
              let url = URL(string: address, encodingInvalidCharacters: false),
              PlayerStreamURLPolicy.isTrustedConfiguredServerURL(url, sameOriginAs: url),
              (1...65535).contains(url.port ?? 80), Self.safePath(url) else { throw SourceIssue.address }
        base = url
    }

    private static func safePath(_ url: URL) -> Bool {
        let path = url.path(percentEncoded: true)
        guard !path.contains("//") else { return false }
        return path.split(separator: "/").allSatisfy { part in
            guard let name = part.removingPercentEncoding else { return false }
            return SourceItem.isLeaf(name) && !name.contains("%")
        }
    }

    func url(_ path: String, folder: Bool = false) throws -> URL {
        var result = base
        if !path.isEmpty {
            for part in path.components(separatedBy: "/") {
                guard SourceItem.isLeaf(part), !part.contains("%") else { throw SourceIssue.address }
                result.appendPathComponent(part)
            }
        }
        if folder && !result.hasDirectoryPath { result.appendPathComponent("", isDirectory: true) }
        try validate(result)
        return result
    }

    func validate(_ url: URL) throws {
        guard PlayerStreamURLPolicy.isTrustedConfiguredServerURL(url, sameOriginAs: base),
              Self.safePath(url), url.pathComponents.starts(with: base.pathComponents) else {
            throw SourceIssue.address
        }
    }

    func child(_ href: String, in folder: URL) -> String? {
        guard !href.contains("\\"), let relative = URL(string: href, relativeTo: folder),
              Self.safePath(relative), let url = URL(string: relative.absoluteString),
              (try? validate(url)) != nil,
              url.pathComponents.dropLast().elementsEqual(folder.pathComponents),
              SourceItem.isLeaf(url.lastPathComponent) else { return nil }
        return url.lastPathComponent
    }

    func credential(for space: URLProtectionSpace, failures: Int, account: SourceAccount?) -> URLCredential? {
        guard let account, failures == 0, !space.isProxy(),
              space.host.lowercased() == base.host?.lowercased(),
              space.protocol?.lowercased() == base.scheme?.lowercased(),
              space.port == (base.port ?? (base.scheme == "https" ? 443 : 80)),
              space.authenticationMethod == NSURLAuthenticationMethodHTTPBasic
                || space.authenticationMethod == NSURLAuthenticationMethodHTTPDigest else { return nil }
        return URLCredential(user: account.username, password: account.password, persistence: .none)
    }

    func checkMode(_ mode: NetworkMode = NetworkModeState.shared.mode) throws {
        guard NetworkModePolicy.allows(.streaming, mode: mode, host: base.host) else { throw SourceIssue.offline }
    }
}

struct SourceResponse: Sendable {
    let http: HTTPURLResponse
    let data: Data
}

enum CloudHTTPFailure: Error { case expired }

enum SourceAddressPolicy {
    /// Where a source may go without encryption, also with a password: this
    /// device, private and link-local addresses, `.local` names and names
    /// without a dot. The same list as for the YAWF server, also for FTP and
    /// NFS, where the system has no rule of its own. Not the question Offline
    /// mode asks (`NetworkModePolicy.isLocal`).
    static func allowsUnencrypted(_ host: String?) -> Bool { LocalNetworkAddress.allowsPlainHTTP(host) }
}

final class SourceHTTP: Sendable {
    let origin: SourceOrigin
    private let session: URLSession
    private let delegate: Delegate

    init(origin: SourceOrigin, account: SourceAccount? = nil,
         configuration: URLSessionConfiguration = .ephemeral) throws {
        self.origin = origin
        if account != nil, origin.base.scheme != "https", !SourceAddressPolicy.allowsUnencrypted(origin.base.host) {
            throw SourceIssue.address
        }
        let delegate = Delegate(origin: origin, account: account)
        self.delegate = delegate
        let config = (configuration.copy() as? URLSessionConfiguration ?? .ephemeral).gated(.streaming)
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 30
        config.httpMaximumConnectionsPerHost = 3
        session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
    }

    deinit { session.invalidateAndCancel() }

    func send(_ request: URLRequest, maximum: Int, status: Int = 200, query: [String: String] = [:]) async throws -> SourceResponse {
        try Task.checkCancellation()
        guard let url = request.url, maximum >= 0 else { throw SourceIssue.address }
        try origin.checkMode()
        try origin.validate(url)
        // URL parameters are built here from API fields, never accepted on
        // the saved origin or on an href. Credentials use headers only.
        var prepared = request
        if !query.isEmpty {
            prepared.url = url.appending(queryItems: query.sorted { $0.key < $1.key }.map {
                URLQueryItem(name: $0.key, value: $0.value)
            })
        }
        return try await transmit(prepared, maximum: maximum, status: status)
    }

    /// Check the complete URL against public destination policy first. Only
    /// cloud requests may carry an opaque provider query, never a DAV href.
    func sendCloud(_ request: URLRequest, maximum: Int, status: Int,
                   lookup: PublicNetworkHostResolver.NumericAddressLookup) async throws -> SourceResponse {
        guard let url = request.url, maximum >= 0, url.scheme == "https",
              var parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              PlayerStreamURLPolicy.permitsResolvedDestination(url, lookup: lookup) else { throw SourceIssue.address }
        parts.percentEncodedQuery = nil
        guard let base = parts.url else { throw SourceIssue.address }
        try origin.validate(base)
        try origin.checkMode()
        return try await transmit(request, maximum: maximum, status: status, cloud: true)
    }

    private func transmit(_ request: URLRequest, maximum: Int, status: Int, cloud: Bool = false) async throws -> SourceResponse {
        try Task.checkCancellation()
        let task = session.dataTask(with: request)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                delegate.start(task, pending: Pending(limit: maximum, status: status, cloud: cloud, result: continuation))
            }
        } onCancel: { task.cancel() }
    }

    private final class Pending {
        let limit: Int
        let status: Int
        let cloud: Bool
        let result: CheckedContinuation<SourceResponse, Error>
        var data = Data()
        var response: HTTPURLResponse?
        init(limit: Int, status: Int, cloud: Bool, result: CheckedContinuation<SourceResponse, Error>) {
            self.limit = limit
            self.status = status
            self.cloud = cloud
            self.result = result
        }
    }

    /// A serial URLSession delegate bounds the body *during* transfer, including
    /// a server ignoring Range or sending a chunked, oversized folder listing.
    private final class Delegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
        let origin: SourceOrigin
        let account: SourceAccount?
        private let lock = NSLock()
        private var pending: [Int: Pending] = [:]

        init(origin: SourceOrigin, account: SourceAccount?) {
            self.origin = origin
            self.account = account
        }

        func start(_ task: URLSessionTask, pending: Pending) {
            lock.withLock { self.pending[task.taskIdentifier] = pending }
            if Task.isCancelled { fail(task, CancellationError()) }
            else { task.resume() }
        }

        private func take(_ task: URLSessionTask) -> Pending? {
            lock.withLock { pending.removeValue(forKey: task.taskIdentifier) }
        }

        private func fail(_ task: URLSessionTask, _ error: Error) {
            take(task)?.result.resume(throwing: error)
            task.cancel()
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
                        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
            let space = challenge.protectionSpace
            if space.authenticationMethod == NSURLAuthenticationMethodServerTrust {
                completionHandler(.performDefaultHandling, nil)
                return
            }
            if (challenge.failureResponse as? HTTPURLResponse)?.statusCode == 401,
               lock.withLock({ pending[task.taskIdentifier]?.cloud == true }) {
                completionHandler(.cancelAuthenticationChallenge, nil)
                fail(task, CloudHTTPFailure.expired)
                return
            }
            guard let credential = origin.credential(for: space, failures: challenge.previousFailureCount, account: account) else {
                completionHandler(.cancelAuthenticationChallenge, nil)
                fail(task, SourceIssue.authentication)
                return
            }
            completionHandler(.useCredential, credential)
        }

        func urlSession(_ session: URLSession, dataTask task: URLSessionDataTask, didReceive response: URLResponse,
                        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
            guard let load = lock.withLock({ pending[task.taskIdentifier] }),
                  let http = response as? HTTPURLResponse, http.url == task.originalRequest?.url else {
                completionHandler(.cancel)
                fail(task, SourceIssue.invalidResponse)
                return
            }
            if load.cloud && http.statusCode == 401 {
                completionHandler(.cancel)
                fail(task, CloudHTTPFailure.expired)
                return
            }
            let issue: SourceIssue?
            switch http.statusCode {
            case 409 where load.cloud && http.url?.host?.hasSuffix(".dropboxapi.com") == true: issue = .missing
            case 401, 403: issue = .authentication
            case 404, 410: issue = .missing
            case 408, 504: issue = .slow
            case 412: issue = .changed
            case 429, 500...503: issue = .unavailable
            case 200 where load.status == 201:
                issue = response.expectedContentLength > load.limit ? .tooLarge : nil
            case load.status: issue = response.expectedContentLength > load.limit ? .tooLarge : nil
            default: issue = load.status == 206 ? .range : .invalidResponse
            }
            if let issue {
                completionHandler(.cancel)
                fail(task, issue)
                return
            }
            load.response = http
            completionHandler(.allow)
        }

        func urlSession(_ session: URLSession, dataTask task: URLSessionDataTask, didReceive data: Data) {
            guard let load = lock.withLock({ pending[task.taskIdentifier] }) else { return }
            guard data.count <= load.limit - load.data.count else { fail(task, SourceIssue.tooLarge); return }
            load.data.append(data)
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            guard let load = take(task) else { return }
            if let error {
                if (error as? URLError)?.code == .cancelled { load.result.resume(throwing: CancellationError()) }
                else { load.result.resume(throwing: SourceIssue.from(error)) }
            } else if let response = load.response {
                load.result.resume(returning: SourceResponse(http: response, data: load.data))
            } else {
                load.result.resume(throwing: SourceIssue.invalidResponse)
            }
        }
    }
}
