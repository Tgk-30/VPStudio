import Foundation
import Network

/// One playback lifetime's loopback-only HLS delivery. The session's provider
/// owns seek/rendition planning and its bounded cache. This server never opens
/// files, proxies URLs, receives account credentials or publishes on the LAN.
final class NativeMediaLoopbackServer: @unchecked Sendable {
    typealias Resource = NativeMediaLoopbackResource
    typealias Provider = @Sendable (Resource) async throws -> Data
    enum Failure: Error, Equatable { case alreadyStarted, stopped, unavailable, resourceUnavailable }
    struct Snapshot: Sendable {
        let activeConnections: Int
        let activeLoads: Int
        let acceptedRequests: Int
        let rejectedConnections: Int
        let expiredResponses: Int
        let sendErrors: Int
        let busyResponses: Int
        let pendingRequests: Int
        let queuedRequests: Int
        let stopped: Bool
    }
    private enum State { case idle, starting, running, stopped }
    private final class Client {
        let id = UUID()
        let connection: NWConnection
        var deadline: DispatchWorkItem?
        var resource: Resource?
        init(_ connection: NWConnection) { self.connection = connection }
    }
    private final class Load {
        let id = UUID()
        var clients: Set<UUID> = []
        var task: Task<Void, Never>?
        var bytes: Data?
        var completed = false
        var cancelled = false
        var failureStatus = 503
    }

    private let listener: NWListener
    private let queue = DispatchQueue(label: "VPStudio.native-loopback", qos: .userInitiated)
    private let lock = NSLock()
    private var provider: Provider?
    private let capability = UUID().uuidString.lowercased()
    private let headerTimeout: TimeInterval
    private let responseTimeout: TimeInterval
    private var state: State = .idle
    private var startContinuation: CheckedContinuation<URL, any Error>?
    private var clients: [UUID: Client] = [:]
    private var loads: [Resource: Load] = [:]
    private var requests: [UUID: NativeMediaLoopbackRequest] = [:]
    private var pending: [UUID: NativeMediaLoopbackRequest] = [:]
    private var pendingOrder: [UUID] = []
    private var acceptedRequests = 0
    private var rejectedConnections = 0
    private var expiredResponses = 0
    private var sendErrors = 0
    private var busyResponses = 0
    private var queuedRequests = 0
    #if DEBUG && targetEnvironment(simulator)
    private let qaCaptionResourceTrace = NativeCaptionResourceTrace(owner: .transport)
    #endif
    // AVKit can overlap old/new rendition requests during item reattachment.
    // Header/body transport slots must not be the source-generation budget.
    private static let maximumConnections = 12
    private static let maximumLoads = 4

    init(headerTimeout: TimeInterval = 5, responseTimeout: TimeInterval = 45, provider: @escaping Provider) throws {
        guard headerTimeout.isFinite, headerTimeout >= 0.05, headerTimeout <= 10,
              responseTimeout.isFinite, responseTimeout >= 0.05, responseTimeout <= 60 else { throw Failure.unavailable }
        self.headerTimeout = headerTimeout
        self.responseTimeout = responseTimeout
        self.provider = provider
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
        listener.newConnectionHandler = { [weak self] connection in self?.accept(connection) ?? connection.cancel() }
        listener.stateUpdateHandler = { [weak self] state in
            switch state {
            case .ready: self?.becameReady()
            case .failed: self?.stop()
            default: break
            }
        }
    }

    deinit { stop() }
    var snapshot: Snapshot {
        lock.withLock { Snapshot(activeConnections: clients.count, activeLoads: loads.count,
                                acceptedRequests: acceptedRequests, rejectedConnections: rejectedConnections,
                                expiredResponses: expiredResponses, sendErrors: sendErrors,
                                busyResponses: busyResponses, pendingRequests: pending.count,
                                queuedRequests: queuedRequests, stopped: state == .stopped) }
    }

    func start() async throws -> URL {
        try Task.checkCancellation()
        try lock.withLock {
            guard state == .idle else { throw state == .stopped ? Failure.stopped : Failure.alreadyStarted }
            state = .starting
        }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let begin = lock.withLock {
                    guard state == .starting else { return false }
                    startContinuation = continuation
                    return true
                }
                guard begin else { continuation.resume(throwing: Failure.stopped); return }
                listener.start(queue: queue)
                queue.asyncAfter(deadline: .now() + 5) { [weak self] in
                    guard let self, self.lock.withLock({ self.state == .starting }) else { return }
                    self.stop()
                }
            }
        } onCancel: { self.stop() }
    }

    /// Synchronously revokes all URLs/connections and requests cancellation of
    /// every provider. The provider must observe cancellation and stop its IO.
    func stop() {
        let stopped: ([Client], [Task<Void, Never>], CheckedContinuation<URL, any Error>?)? = lock.withLock {
            guard state != .stopped else { return nil }
            state = .stopped
            let result = (Array(clients.values), loads.values.compactMap(\.task), startContinuation)
            clients.removeAll(); loads.removeAll(); requests.removeAll(); startContinuation = nil; provider = nil
            pending.removeAll(); pendingOrder.removeAll()
            return result
        }
        guard let stopped else { return }
        listener.cancel()
        for client in stopped.0 {
            client.deadline?.cancel(); client.connection.stateUpdateHandler = nil; client.connection.cancel()
        }
        stopped.1.forEach { $0.cancel() }
        stopped.2?.resume(throwing: Failure.stopped)
    }

    private func becameReady() {
        guard let port = listener.port,
              let url = URL(string: "http://127.0.0.1:\(port.rawValue)/vp/\(capability)/master.m3u8") else { stop(); return }
        let continuation = lock.withLock {
            guard state == .starting else { return nil as CheckedContinuation<URL, any Error>? }
            state = .running
            let result = startContinuation; startContinuation = nil
            return result
        }
        continuation?.resume(returning: url)
    }

    private func accept(_ connection: NWConnection) {
        let client = Client(connection)
        let allowed = lock.withLock {
            guard state == .running else { return false }
            guard clients.count < Self.maximumConnections else { rejectedConnections += 1; return false }
            clients[client.id] = client
            return true
        }
        guard allowed else { connection.cancel(); return }
        connection.stateUpdateHandler = { [weak self] state in
            switch state { case .failed, .cancelled: self?.finish(client.id); default: break }
        }
        connection.start(queue: queue)
        setDeadline(client.id, seconds: headerTimeout)
        receive(client.id, header: Data())
    }

    private func setDeadline(_ id: UUID, seconds: TimeInterval) {
        let deadline = DispatchWorkItem { [weak self] in
            guard let self else { return }
            let queued = self.lock.withLock {
                if self.pending.removeValue(forKey: id) != nil {
                    self.pendingOrder.removeAll { $0 == id }
                    self.expiredResponses += 1; self.busyResponses += 1
                    return true
                }
                if self.clients[id]?.resource != nil { self.expiredResponses += 1 }
                return false
            }
            if queued { self.respond(id, status: 503) }
            else { self.finish(id) }
        }
        let active = lock.withLock {
            guard let client = clients[id] else { return false }
            client.deadline?.cancel(); client.deadline = deadline
            return true
        }
        if active { queue.asyncAfter(deadline: .now() + seconds, execute: deadline) }
    }

    private func receive(_ id: UUID, header: Data) {
        guard let connection = lock.withLock({ clients[id]?.connection }) else { return }
        connection.receive(minimumIncompleteLength: 1, maximumLength: 4_096) { [weak self] data, _, complete, error in
            guard let self else { connection.cancel(); return }
            guard error == nil, let data, !data.isEmpty,
                  data.count <= NativeMediaLoopbackRequest.maximumHeaderBytes - header.count else { self.finish(id); return }
            let bytes = header + data
            if bytes.range(of: Data("\r\n\r\n".utf8)) != nil {
                do {
                    guard let port = self.listener.port else { self.finish(id); return }
                    let request = try NativeMediaLoopbackRequest(header: bytes, capability: self.capability, port: port.rawValue)
                    self.setDeadline(id, seconds: self.responseTimeout)
                    self.load(request, client: id)
                } catch let failure as NativeMediaLoopbackRequest.Failure {
                    let status: Int
                    switch failure { case .forbidden: status = 403; case .notFound: status = 404; case .methodNotAllowed: status = 405; case .invalidRange: status = 416; case .malformed: status = 400 }
                    self.respond(id, status: status)
                } catch { self.respond(id, status: 400) }
            } else if complete { self.finish(id) }
            else { self.receive(id, header: bytes) }
        }
    }

    private func load(_ request: NativeMediaLoopbackRequest, client id: UUID, countsRequest: Bool = true) {
        var queued = false
        let result: (Load, Bool)? = lock.withLock {
            guard state == .running, let client = clients[id] else { return nil }
            if countsRequest { acceptedRequests = acceptedRequests == Int.max ? Int.max : acceptedRequests + 1 }
            if let existing = loads[request.resource], !existing.cancelled {
                existing.clients.insert(id); client.resource = request.resource
                requests[id] = request
                return (existing, false)
            }
            // Accepted clients already bound this queue to twelve small requests.
            // Keep four provider jobs, but do not turn an ordinary AVKit burst
            // into a lost segment while the earlier requests finish.
            if loads.count >= Self.maximumLoads || loads[request.resource] != nil {
                if pending[id] == nil { pendingOrder.append(id); queuedRequests += 1 }
                pending[id] = request; queued = true
                return nil
            }
            let load = Load(); load.clients.insert(id)
            loads[request.resource] = load; client.resource = request.resource
            requests[id] = request
            return (load, true)
        }
        guard let (load, isNew) = result else { if !queued { respond(id, status: 503) }; return }
        // Keep the per-client method/range separate even when bytes coalesce.
        if let bytes = lock.withLock({ load.bytes }) { respond(id, bytes: bytes, request: request); return }
        if let status = lock.withLock({ load.completed ? load.failureStatus : nil }) { respond(id, status: status); return }
        guard isNew else { return }
        guard let provider = lock.withLock({ self.provider }) else { finish(id); return }
        let resource = request.resource, loadID = load.id
        let task = Task.detached(priority: .userInitiated) { [weak self] () -> Void in
            let result: Result<Data, any Error>
            do { try Task.checkCancellation(); result = .success(try await provider(resource)) }
            catch { result = .failure(error) }
            self?.queue.async { [weak self] in self?.completed(resource, loadID: loadID, result: result) }
        }
        let keep = lock.withLock {
            guard state == .running, loads[resource] === load, !load.cancelled else { return false }
            load.task = task
            return true
        }
        if !keep { task.cancel() }
    }

    private func completed(_ resource: Resource, loadID: UUID, result: Result<Data, any Error>) {
        defer { drainPending() }
        let waiting: [(UUID, NativeMediaLoopbackRequest)] = lock.withLock {
            guard state == .running, let load = loads[resource], load.id == loadID else { return [] }
            guard !load.cancelled, !load.clients.isEmpty else { loads[resource] = nil; return [] }
            load.completed = true
            if case .success(let bytes) = result, bytes.count <= resource.maximumBytes { load.bytes = bytes }
            if case .failure(let error) = result, (error as? Failure) == .resourceUnavailable { load.failureStatus = 404 }
            return load.clients.compactMap { id in requests[id].map { (id, $0) } }
        }
        for (id, request) in waiting {
            switch result {
            case .success(let bytes) where bytes.count <= resource.maximumBytes: respond(id, bytes: bytes, request: request)
            case .failure(let failure) where (failure as? Failure) == .resourceUnavailable: respond(id, status: 404)
            default: respond(id, status: 503)
            }
        }
    }

    private func drainPending() {
        while true {
            let next: (UUID, NativeMediaLoopbackRequest)? = lock.withLock {
                guard state == .running else { return nil }
                for id in pendingOrder {
                    guard clients[id] != nil, let request = pending[id] else { continue }
                    if let existing = loads[request.resource] {
                        if existing.cancelled { continue }
                    } else if loads.count >= Self.maximumLoads { continue }
                    pending[id] = nil; pendingOrder.removeAll { $0 == id }
                    return (id, request)
                }
                return nil
            }
            guard let (id, request) = next else { return }
            load(request, client: id, countsRequest: false)
        }
    }

    private func respond(_ id: UUID, bytes: Data, request: NativeMediaLoopbackRequest) {
        do {
            let range = try request.range?.resolve(length: bytes.count)
            respond(id, status: range == nil ? 200 : 206, bytes: bytes, range: range,
                    contentType: request.resource.contentType, isHead: request.isHead)
        } catch {
            respond(id, status: 416, extra: "Content-Range: bytes */\(bytes.count)\r\n")
        }
    }

    private func respond(_ id: UUID, status: Int, bytes: Data = Data(), range: Range<Int>? = nil,
                         contentType: String = "application/octet-stream", isHead: Bool = false, extra: String = "") {
        guard let connection = lock.withLock({ clients[id]?.connection }) else { return }
        let bounds = range ?? 0..<bytes.count
        let reason: String
        switch status { case 200: reason = "OK"; case 206: reason = "Partial Content"; case 400: reason = "Bad Request"; case 403: reason = "Forbidden"; case 404: reason = "Not Found"; case 405: reason = "Method Not Allowed"; case 416: reason = "Range Not Satisfiable"; default: reason = "Service Unavailable" }
        var header = "HTTP/1.1 \(status) \(reason)\r\nContent-Length: \(bounds.count)\r\nContent-Type: \(contentType)\r\nAccept-Ranges: bytes\r\nCache-Control: no-store\r\nX-Content-Type-Options: nosniff\r\nConnection: close\r\n"
        if let range { header += "Content-Range: bytes \(range.lowerBound)-\(range.upperBound - 1)/\(bytes.count)\r\n" }
        if status == 405 { header += "Allow: GET, HEAD\r\n" }
        header += extra + "\r\n"
        #if DEBUG && targetEnvironment(simulator)
        traceCaptionResponse(id, phase: .response, bytes: bytes, status: status)
        #endif
        connection.send(content: Data(header.utf8), completion: .contentProcessed { [weak self] error in
            guard let self else { connection.cancel(); return }
            #if DEBUG && targetEnvironment(simulator)
            self.traceCaptionResponse(id, phase: error == nil ? .headerProcessed : .headerFailed, bytes: bytes, status: status)
            #endif
            if error != nil { self.lock.withLock { self.sendErrors += 1 } }
            if error != nil || isHead || bounds.isEmpty { self.finish(id) }
            else { self.sendBody(id, bytes: bytes, remaining: bounds) }
        })
    }

    private func sendBody(_ id: UUID, bytes: Data, remaining: Range<Int>) {
        guard let connection = lock.withLock({ clients[id]?.connection }) else { return }
        let end = min(remaining.upperBound, remaining.lowerBound + 64 * 1_024)
        let chunk = bytes.subdata(in: (bytes.startIndex + remaining.lowerBound)..<(bytes.startIndex + end))
        connection.send(content: chunk, completion: .contentProcessed { [weak self] error in
            guard let self else { connection.cancel(); return }
            #if DEBUG && targetEnvironment(simulator)
            if error != nil || end == remaining.upperBound {
                self.traceCaptionResponse(id, phase: error == nil ? .bodyProcessed : .bodyFailed, bytes: bytes)
            }
            #endif
            if error != nil { self.lock.withLock { self.sendErrors += 1 } }
            if error != nil || end == remaining.upperBound { self.finish(id) }
            else { self.sendBody(id, bytes: bytes, remaining: end..<remaining.upperBound) }
        })
    }

    #if DEBUG && targetEnvironment(simulator)
    private func traceCaptionResponse(_ id: UUID, phase: NativeCaptionResourceTrace.Phase, bytes: Data, status: Int? = nil) {
        guard let request = lock.withLock({ requests[id] }), case .subtitle = request.resource else { return }
        let bounds = (try? request.range?.resolve(length: bytes.count)) ?? 0..<bytes.count
        qaCaptionResourceTrace.record(request.resource, phase: phase, bytes: bytes, requestID: id,
            status: status, isHead: request.isHead, bodyRange: bounds)
    }
    #endif

    private func finish(_ id: UUID) {
        let result: (Client, Task<Void, Never>?)? = lock.withLock {
            guard let client = clients.removeValue(forKey: id) else { return nil }
            requests[id] = nil
            pending[id] = nil; pendingOrder.removeAll { $0 == id }
            var cancelled: Task<Void, Never>?
            if let resource = client.resource, let load = loads[resource] {
                load.clients.remove(id)
                if load.clients.isEmpty {
                    if load.completed { loads[resource] = nil }
                    else { load.cancelled = true; cancelled = load.task }
                }
            }
            return (client, cancelled)
        }
        guard let result else { return }
        result.0.deadline?.cancel(); result.0.connection.stateUpdateHandler = nil
        result.0.connection.cancel(); result.1?.cancel()
        queue.async { [weak self] in self?.drainPending() }
    }
}
