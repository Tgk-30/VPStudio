import Foundation
import Network

/// Task-owned loopback server for real URLSession/AVIO tests, not a player
/// endpoint. No LAN listener, provider credentials, disk writes or proxying.
final class NativeMediaRangeFixtureServer: @unchecked Sendable {
    enum Failure: Error { case unavailable }
    private let listener: NWListener
    private let queue = DispatchQueue(label: "VPStudioTests.native-range-server", qos: .userInitiated)
    private let lock = NSLock()
    private let media: Data
    private let redirects: Bool
    private let unavailableRequest: Int?
    /// Every request from this ordinal on fails: the link has died for good.
    private let deadFromRequest: Int?
    private let maximumResponseBytes: Int?
    private let rangeResponseDelay: TimeInterval
    private let mediaPath: String
    private let avAssetContentType: String?
    private var connections: [NWConnection] = []
    private var requests: [String] = []
    private var failed = false
    private var stopped = false
    private var acceptedConnections = 0
    private var servedBytes = 0
    private var shortenedResponses = 0
    var receivedRequests: [String] { lock.withLock { requests } }
    var connectionCount: Int { lock.withLock { acceptedConnections } }
    var responseBodyByteCount: Int { lock.withLock { servedBytes } }
    var shortenedResponseCount: Int { lock.withLock { shortenedResponses } }

    init(media: Data, redirects: Bool = false, unavailableRequest: Int? = nil, deadFromRequest: Int? = nil,
         maximumResponseBytes: Int? = nil,
         mediaPath: String = "/media", avAssetContentType: String? = nil, rangeResponseDelay: TimeInterval = 0) throws {
        self.media = media
        self.redirects = redirects
        self.unavailableRequest = unavailableRequest
        self.deadFromRequest = deadFromRequest
        self.maximumResponseBytes = maximumResponseBytes
        self.rangeResponseDelay = rangeResponseDelay
        self.mediaPath = mediaPath
        self.avAssetContentType = avAssetContentType
        guard maximumResponseBytes.map({ $0 > 0 }) ?? true else { throw Failure.unavailable }
        guard rangeResponseDelay.isFinite, (0...0.5).contains(rangeResponseDelay) else { throw Failure.unavailable }
        guard mediaPath.hasPrefix("/"), mediaPath.utf8.allSatisfy({ (33...126).contains($0) }) else { throw Failure.unavailable }
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
    }

    func start() throws -> URL {
        let ready = DispatchSemaphore(value: 0)
        listener.stateUpdateHandler = { [weak self] state in
            switch state {
            case .ready: ready.signal()
            case .failed:
                self?.lock.withLock { self?.failed = true }
                ready.signal()
            default: break
            }
        }
        listener.newConnectionHandler = { [weak self] connection in self?.accept(connection) }
        listener.start(queue: queue)
        guard ready.wait(timeout: .now() + 5) == .success,
              !lock.withLock({ failed }), let port = listener.port else {
            stop()
            throw Failure.unavailable
        }
        return URL(string: "http://127.0.0.1:\(port.rawValue)\(mediaPath)")!
    }

    func stop() {
        let active: [NWConnection]? = lock.withLock {
            guard !stopped else { return nil }
            stopped = true
            let active = connections
            connections = []
            return active
        }
        guard let active else { return }
        listener.cancel()
        active.forEach { $0.cancel() }
    }

    deinit { stop() }

    private func accept(_ connection: NWConnection) {
        let allowed = lock.withLock {
            guard !stopped, connections.count < 512 else { return false }
            connections.append(connection)
            acceptedConnections += 1
            return true
        }
        guard allowed else { connection.cancel(); return }
        connection.start(queue: queue)
        receive(connection, header: Data())
    }

    private func receive(_ connection: NWConnection, header: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 4_096) { [weak self] data, _, complete, error in
            guard let self, error == nil, let data, !data.isEmpty, header.count + data.count <= 8_192 else {
                connection.cancel(); return
            }
            let bytes = header + data
            guard bytes.range(of: Data("\r\n\r\n".utf8)) != nil else {
                if complete { connection.cancel() } else { self.receive(connection, header: bytes) }
                return
            }
            let request = String(decoding: bytes, as: UTF8.self)
            let ordinal = self.lock.withLock {
                self.requests.append(request)
                return self.requests.count
            }
            if let type = self.avAssetContentType, request.hasPrefix("HEAD \(self.mediaPath) HTTP/1.1\r\n") {
                let fields = "HTTP/1.1 200 OK\r\nContent-Length: \(self.media.count)\r\nContent-Type: \(type)\r\nAccept-Ranges: bytes\r\nConnection: keep-alive\r\n\r\n"
                self.send(Data(fields.utf8), connection: connection, keepAlive: true)
                return
            }
            guard request.hasPrefix("GET \(self.mediaPath) HTTP/1.1\r\n") else { connection.cancel(); return }
            if self.redirects {
                let message = "HTTP/1.1 302 Found\r\nLocation: /never-contacted\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
                self.send(Data(message.utf8), connection: connection)
                return
            }
            let value = request.components(separatedBy: "\r\n").first { $0.lowercased().hasPrefix("range: bytes=") }
            if value == nil, let type = self.avAssetContentType {
                let fields = "HTTP/1.1 200 OK\r\nContent-Length: \(self.media.count)\r\nContent-Type: \(type)\r\nAccept-Ranges: bytes\r\nConnection: keep-alive\r\n\r\n"
                self.lock.withLock { self.servedBytes += self.media.count }
                self.send(Data(fields.utf8) + self.media, connection: connection, keepAlive: true)
                return
            }
            var bounds = value?.split(separator: "=").last?.split(separator: "-").compactMap { Int($0) } ?? []
            if self.avAssetContentType != nil, value?.hasSuffix("-") == true, bounds.count == 1 {
                bounds.append(self.media.count - 1)
            }
            guard bounds.count == 2, bounds[0] >= 0, bounds[0] < self.media.count, bounds[1] >= bounds[0] else {
                connection.cancel(); return
            }
            if ordinal == self.unavailableRequest || self.deadFromRequest.map({ ordinal >= $0 }) == true {
                let response = "HTTP/1.1 503 Service Unavailable\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
                self.send(Data(response.utf8), connection: connection)
                return
            }
            let start = bounds[0], requestedEnd = min(bounds[1], self.media.count - 1)
            let length = min(requestedEnd - start + 1, self.maximumResponseBytes ?? Int.max)
            let end = start + length - 1
            let body = self.media.subdata(in: start..<(end + 1))
            self.lock.withLock {
                self.servedBytes += body.count
                if end < requestedEnd { self.shortenedResponses += 1 }
            }
            let fields = "HTTP/1.1 206 Partial Content\r\nContent-Length: \(body.count)\r\nContent-Range: bytes \(start)-\(end)/\(self.media.count)\r\nETag: \"native-range-fixture\"\r\nContent-Type: \(self.avAssetContentType ?? "video/x-matroska")\r\nAccept-Ranges: bytes\r\nConnection: keep-alive\r\n\r\n"
            if self.rangeResponseDelay == 0 {
                self.send(Data(fields.utf8) + body, connection: connection, keepAlive: true)
            } else {
                self.queue.asyncAfter(deadline: .now() + self.rangeResponseDelay) { [weak self] in
                    self?.send(Data(fields.utf8) + body, connection: connection, keepAlive: true)
                }
            }
        }
    }

    private func send(_ data: Data, connection: NWConnection, keepAlive: Bool = false) {
        connection.send(content: data, completion: .contentProcessed { [weak self] error in
            if error == nil, keepAlive, let self {
                self.receive(connection, header: Data())
                return
            }
            connection.cancel()
            self?.lock.withLock { self?.connections.removeAll { $0 === connection } }
        })
    }
}
