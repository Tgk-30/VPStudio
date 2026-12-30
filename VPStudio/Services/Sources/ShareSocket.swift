import Foundation
import Network

struct ShareEndpoint: Sendable {
    let host: String
    let port: UInt16
    let tls: Bool
    let root: String

    init(address: String, scheme: String, defaultPort: UInt16) throws {
        guard let url = URL(string: address, encodingInvalidCharacters: false),
              url.scheme?.lowercased() == scheme, let host = url.host, !host.isEmpty,
              url.user == nil, url.password == nil, url.query == nil, url.fragment == nil,
              let port = UInt16(exactly: url.port ?? Int(defaultPort)), port > 0,
              !address.contains("\\"), address.utf8.count <= 2048 else { throw SourceIssue.address }
        let names = try url.path(percentEncoded: true).split(separator: "/").map { part -> String in
            guard let name = part.removingPercentEncoding, SourceItem.isLeaf(name) else { throw SourceIssue.address }
            return name
        }
        self.host = host.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        self.port = port
        tls = scheme == "ftps"
        root = "/" + names.joined(separator: "/")
    }

    func path(_ relative: String) throws -> String {
        if relative.isEmpty { return root }
        guard relative.components(separatedBy: "/").allSatisfy(SourceItem.isLeaf),
              relative.utf8.count <= 4096 else { throw SourceIssue.address }
        return (root == "/" ? root : root + "/") + relative
    }

    func checkMode() throws {
        guard NetworkModePolicy.allows(.streaming, mode: NetworkModeState.shared.mode, host: host) else {
            throw SourceIssue.offline
        }
    }
}

protocol ShareSocket: AnyObject, Sendable {
    func send(_ data: Data) async throws
    func receive(maximum: Int) async throws -> Data
    func close()
}

/// Single-owner, read-only protocol transport. The timeout bounds the whole
/// operation, not just each individual trickle of bytes.
final class ShareTCP: ShareSocket, @unchecked Sendable {
    typealias Connect = @Sendable (ShareEndpoint, UInt16) throws -> any ShareSocket
    static let connect: Connect = { try ShareTCP(endpoint: $0, port: $1) }
    private let connection: NWConnection
    private let endpoint: ShareEndpoint
    private let deadline = ContinuousClock.now + .seconds(25)
    private let timer: DispatchSourceTimer

    private init(endpoint: ShareEndpoint, port: UInt16) throws {
        try endpoint.checkMode()
        guard let port = NWEndpoint.Port(rawValue: port) else { throw SourceIssue.address }
        self.endpoint = endpoint
        connection = NWConnection(host: NWEndpoint.Host(endpoint.host), port: port, using: endpoint.tls ? .tls : .tcp)
        let queue = DispatchQueue(label: "VPStudio.share.tcp")
        timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 25)
        timer.setEventHandler { [weak connection] in connection?.cancel() }
        timer.resume()
        connection.start(queue: queue)
    }

    deinit { close() }

    func close() {
        timer.cancel()
        connection.cancel()
    }

    private func check(_ error: NWError?) throws {
        try Task.checkCancellation()
        if ContinuousClock.now >= deadline { throw SourceIssue.slow }
        if error != nil { throw SourceIssue.unavailable }
    }

    func send(_ data: Data) async throws {
        try endpoint.checkMode()
        try check(nil)
        let error = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                connection.send(content: data, completion: .contentProcessed { continuation.resume(returning: $0) })
            }
        } onCancel: { close() }
        try check(error)
    }

    func receive(maximum: Int) async throws -> Data {
        guard maximum > 0 else { throw SourceIssue.invalidResponse }
        try endpoint.checkMode()
        try check(nil)
        let pair: (Data?, NWError?) = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                connection.receive(minimumIncompleteLength: 1, maximumLength: min(maximum, 128 * 1024)) { data, _, _, error in
                    continuation.resume(returning: (data, error))
                }
            }
        } onCancel: { close() }
        try check(pair.1)
        return pair.0 ?? Data()
    }
}
