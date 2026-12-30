import Foundation
import Network

/// Task-owned loopback server for HLS tests: several resources by path, each
/// served with byte ranges and an ETag like a static CDN. Every request is
/// logged, so a test can prove which reader fetched what. No LAN listener.
final class NativeMediaMultiFixtureServer: @unchecked Sendable {
    enum Failure: Error { case unavailable }
    private let listener: NWListener
    private let queue = DispatchQueue(label: "VPStudioTests.native-multi-server", qos: .userInitiated)
    private let lock = NSLock()
    private var resources: [String: Data]
    private var connections: [NWConnection] = []
    private var requests: [String] = []
    private var stopped = false
    private var failed = false
    private var open = 0
    private var mostOpen = 0
    private var accepted = 0
    private(set) var port: UInt16 = 0

    /// Connections ever accepted, and the most open at once: a provider that
    /// allows one connection per link (TorBox) throttles a reader using more.
    var acceptedConnections: Int { lock.withLock { accepted } }
    var peakOpenConnections: Int { lock.withLock { mostOpen } }

    /// Arrival time (system uptime) and Range header of every request.
    private var timed: [(uptime: TimeInterval, range: String)] = []
    var timedRanges: [(uptime: TimeInterval, range: String)] { lock.withLock { timed } }
    /// Seconds before each response is sent (a slow CDN's first byte).
    private var delay: TimeInterval = 0
    /// Requests from this count on (1-based) are held this long before replying:
    /// a CDN that stops answering mid-film, as one did on the headset.
    private var stall: (fromRequest: Int, seconds: TimeInterval)?
    func setResponseDelay(_ seconds: TimeInterval) { lock.withLock { delay = seconds } }
    func setStall(fromRequest: Int, seconds: TimeInterval) { lock.withLock { stall = (fromRequest, seconds) } }
    func clearStall() { lock.withLock { stall = nil } }
    /// While set, every request is answered by closing its connection: a CDN
    /// that drops the player mid-film, as the headset saw after about an hour.
    private var dropping = false
    private var drops = 0
    func setDropping(_ on: Bool) { lock.withLock { dropping = on } }
    var droppedRequests: Int { lock.withLock { drops } }

    /// Full request heads (request line and headers), in arrival order.
    var receivedRequests: [String] { lock.withLock { requests } }
    /// Just the request paths.
    var requestedPaths: [String] {
        receivedRequests.compactMap { $0.split(separator: " ", maxSplits: 2).dropFirst().first.map(String.init) }
    }

    init(resources: [String: Data]) throws {
        self.resources = resources
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
    }

    func set(_ path: String, _ data: Data) { lock.withLock { resources[path] = data } }

    /// Starts listening; returns the origin (`http://127.0.0.1:<port>`).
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
        guard ready.wait(timeout: .now() + 5) == .success, !lock.withLock({ failed }), let port = listener.port else {
            stop()
            throw Failure.unavailable
        }
        self.port = port.rawValue
        return URL(string: "http://127.0.0.1:\(port.rawValue)")!
    }

    func stop() {
        let active: [NWConnection]? = lock.withLock {
            guard !stopped else { return nil }
            stopped = true
            defer { connections = [] }
            return connections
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
            return true
        }
        guard allowed else { connection.cancel(); return }
        lock.withLock { accepted += 1; open += 1; mostOpen = max(mostOpen, open) }
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .cancelled, .failed: self?.lock.withLock { self?.open -= 1 }
            default: break
            }
        }
        connection.start(queue: queue)
        receive(connection, header: Data())
    }

    private func receive(_ connection: NWConnection, header: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 4_096) { [weak self] data, _, complete, error in
            guard let self, error == nil, let data, !data.isEmpty, header.count + data.count <= 16_384 else {
                connection.cancel(); return
            }
            let bytes = header + data
            guard let end = bytes.range(of: Data("\r\n\r\n".utf8)) else {
                if complete { connection.cancel() } else { self.receive(connection, header: bytes) }
                return
            }
            let head = String(decoding: bytes[..<end.lowerBound], as: UTF8.self)
            let range = head.components(separatedBy: "\r\n").first { $0.lowercased().hasPrefix("range:") } ?? "-"
            let wait: TimeInterval = self.lock.withLock {
                self.requests.append(head)
                self.timed.append((ProcessInfo.processInfo.systemUptime, range))
                if let stall = self.stall, self.timed.count >= stall.fromRequest { return stall.seconds }
                return self.delay
            }
            if wait > 0 {
                self.queue.asyncAfter(deadline: .now() + wait) { self.respond(to: head, on: connection) }
            } else {
                self.respond(to: head, on: connection)
            }
            let rest = bytes[end.upperBound...]
            self.receive(connection, header: Data(rest))
        }
    }

    private func respond(to head: String, on connection: NWConnection) {
        let lines = head.components(separatedBy: "\r\n")
        let parts = lines.first?.split(separator: " ") ?? []
        guard parts.count >= 2, parts[0] == "GET" || parts[0] == "HEAD" else { connection.cancel(); return }
        let drop: Bool = lock.withLock {
            if dropping { drops += 1 }
            return dropping
        }
        guard !drop else { connection.cancel(); return }
        let path = String(parts[1].split(separator: "?", maxSplits: 1).first ?? "")
        guard let body = lock.withLock({ resources[path] }) else {
            send(Data("HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\n\r\n".utf8), on: connection)
            return
        }
        let etag = "\"\(body.count)-\(body.hashValue & 0xffff)\""
        let range = lines.first { $0.lowercased().hasPrefix("range: bytes=") }
            .map { String($0.dropFirst("range: bytes=".count)).split(separator: "-", omittingEmptySubsequences: false) }
        guard let range, range.count == 2, let first = Int(range[0]), first < body.count else {
            let fields = "HTTP/1.1 200 OK\r\nContent-Length: \(body.count)\r\nETag: \(etag)\r\nAccept-Ranges: bytes\r\n\r\n"
            send(Data(fields.utf8) + (parts[0] == "HEAD" ? Data() : body), on: connection)
            return
        }
        let last = min(Int(range[1]) ?? body.count - 1, body.count - 1)
        let slice = body.subdata(in: first..<(last + 1))
        let fields = "HTTP/1.1 206 Partial Content\r\nContent-Range: bytes \(first)-\(last)/\(body.count)\r\n"
            + "Content-Length: \(slice.count)\r\nETag: \(etag)\r\nAccept-Ranges: bytes\r\n\r\n"
        send(Data(fields.utf8) + slice, on: connection)
    }

    private func send(_ data: Data, on connection: NWConnection) {
        connection.send(content: data, completion: .contentProcessed { _ in })
    }
}
