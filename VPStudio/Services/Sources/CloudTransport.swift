import Foundation
import Synchronization

/// Fixed API hosts and a separate anonymous download path. In particular a
/// Graph download capability is neither a saved origin nor a bearer target.
final class CloudTransport: Sendable {
    private let channels = Mutex<[String: SourceHTTP]>([:])
    private let configuration: URLSessionConfiguration
    private let lookup: PublicNetworkHostResolver.NumericAddressLookup
    private let mode: @Sendable () -> NetworkMode

    init(configuration: URLSessionConfiguration = .ephemeral,
         lookup: @escaping PublicNetworkHostResolver.NumericAddressLookup = PublicNetworkHostResolver.systemNumericAddresses,
         mode: @escaping @Sendable () -> NetworkMode = { NetworkModeState.shared.mode }) {
        self.configuration = configuration
        self.lookup = lookup
        self.mode = mode
    }

    func checkMode() throws {
        guard NetworkModePolicy.allows(.streaming, mode: mode(), host: nil) else { throw SourceIssue.offline }
    }

    func checkPublic(_ url: URL) throws {
        try checkURL(url)
        guard PlayerStreamURLPolicy.permitsResolvedDestination(url, lookup: lookup) else { throw SourceIssue.address }
    }

    private func checkURL(_ url: URL) throws {
        try checkMode()
        guard url.scheme == "https", url.port == nil, url.fragment == nil, url.user == nil, url.password == nil,
              url.absoluteString.utf8.count <= 64 * 1024 else { throw SourceIssue.address }
    }

    func request(_ address: String) throws -> URLRequest {
        guard let url = URL(string: address, encodingInvalidCharacters: false) else { throw SourceIssue.address }
        return URLRequest(url: url)
    }

    static func isDeliveryHost(_ host: String) -> Bool {
        guard host.utf8.allSatisfy({ (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 46 }),
              !host.hasPrefix("."), !host.contains("..") else { return false }
        // Some personal accounts are handed download links on this one host
        // in place of files.1drv.com. Exact match only.
        return host.hasSuffix(".files.1drv.com") || host.hasSuffix(".files.live.com")
            || host.hasSuffix(".sharepoint.com") || host.hasSuffix(".sharepointonline.com")
            || host == "my.microsoftpersonalcontent.com"
    }

    func send(_ request: URLRequest, maximum: Int, status: Int = 200) async throws -> SourceResponse {
        try Task.checkCancellation()
        guard let url = request.url, let host = url.host?.lowercased() else { throw SourceIssue.address }
        switch host {
        case "www.googleapis.com", "oauth2.googleapis.com", "api.dropboxapi.com", "content.dropboxapi.com",
             "graph.microsoft.com", "login.microsoftonline.com": break
        default:
            guard Self.isDeliveryHost(host), request.httpMethod == "GET", request.httpBody == nil,
                  request.value(forHTTPHeaderField: "Authorization") == nil else { throw SourceIssue.address }
        }
        try checkURL(url)
        let channel = try channels.withLock { channels -> SourceHTTP in
            if let existing = channels[host] { return existing }
            let new = try SourceHTTP(origin: SourceOrigin("https://" + host), configuration: configuration)
            if channels.count >= 12 { channels.removeAll() }
            channels[host] = new
            return new
        }
        try checkMode()
        return try await channel.sendCloud(request, maximum: maximum, status: status, lookup: lookup)
    }
}

/// Serialize only short SecretStore writes against forget; never hold a
/// mutation permit over network I/O. All readers share one refresh per source.
actor CloudAccess {
    static let shared = CloudAccess()
    private var refreshes: [String: Task<CloudGrant, Error>] = [:]
    private var writing = false
    private var waiting = [CheckedContinuation<Void, Never>]()

    private func beginWrite() async {
        if writing {
            await withCheckedContinuation { waiting.append($0) }
        } else { writing = true }
    }

    private func endWrite() {
        if waiting.isEmpty { writing = false }
        else { waiting.removeFirst().resume() }
    }

    func forget(_ source: MediaSource, store: MediaSourceStore) async throws {
        await beginWrite()
        defer { endWrite() }
        refreshes[source.id]?.cancel()
        try await store.removeSource(source)
    }

    func replace(_ grant: CloudGrant, previous: CloudGrant?, source: MediaSource, store: MediaSourceStore) async throws {
        await beginWrite()
        defer { endWrite() }
        try Task.checkCancellation()
        guard let saved = try await store.account(for: source)?.cloud,
              saved.kind == source.kind, previous == nil || saved == previous else { throw SourceIssue.authentication }
        guard saved.identity == grant.identity, saved.clientID == grant.clientID, saved.kind == grant.kind else {
            throw SourceIssue.cloudAccount
        }
        try await store.saveAccount(grant.account, for: source)
    }

    func grant(for source: MediaSource, store: MediaSourceStore, network: CloudTransport,
               rejecting access: String? = nil) async throws -> CloudGrant {
        try Task.checkCancellation()
        try network.checkMode()
        guard await store.gate.isCurrent(generation: store.generation),
              let saved = try await store.account(for: source)?.cloud,
              source.kind == saved.kind, source.address == saved.kind.cloudOrigin else { throw SourceIssue.authentication }
        if saved.expiry.timeIntervalSinceNow > 60, saved.access != access { return saved }
        if let active = refreshes[source.id] { return try await active.value }
        let task = Task<CloudGrant, Error> {
            // A concurrent reader may have finished rotating while we awaited
            // the original SecretStore read.
            guard let current = try await store.account(for: source)?.cloud else { throw SourceIssue.authentication }
            if current != saved { return current }
            let auth = try CloudAuthorization(kind: saved.kind, clientID: saved.clientID)
            let renewed = try await auth.refresh(saved, using: network)
            try await replace(renewed, previous: saved, source: source, store: store)
            return renewed
        }
        refreshes[source.id] = task
        defer { refreshes[source.id] = nil }
        return try await task.value
    }
}
