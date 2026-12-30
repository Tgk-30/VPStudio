import CoreGraphics
import Foundation

enum ArtworkLoadPurpose: Sendable {
    case display, preload

    var priority: TaskPriority { self == .preload ? .utility : .userInitiated }

    func request(for url: URL) -> URLRequest {
        var request = URLRequest(url: url)
        if self == .preload {
            // Recheck at transport time even if the path changed since admission.
            request.allowsExpensiveNetworkAccess = false
            request.allowsConstrainedNetworkAccess = false
        }
        return request
    }
}

/// Limits concurrent compressed bodies and ImageIO work across browsing surfaces.
actor SecureArtworkRequestPool {
    struct Request: Hashable, Sendable {
        let url: URL
        let maximumPixelSize: Int
    }

    typealias Loader = @Sendable (Request) async throws -> CGImage
    typealias GenerationLoader = @Sendable (Request, Int) async throws -> CGImage
    typealias PurposeLoader = @Sendable (Request, Int, ArtworkLoadPurpose) async throws -> CGImage
    enum PreloadResult { case busy, skipped, ready }
    enum PreloadError: Error { case busy, transportUnavailable }

    private struct Waiter {
        let continuation: CheckedContinuation<CGImage, any Error>
        let alternateSizes: [Int]
    }

    private struct Flight {
        let id = UUID()
        let generation: Int
        let purpose: ArtworkLoadPurpose
        var waiters: [UUID: Waiter]
        var worker: Task<Void, Never>?
    }

    private let cache: SecureArtworkMemoryCache
    private let limit: Int
    private let respectsKnownMissing: Bool
    private let load: PurposeLoader
    private var flightGeneration: Int?
    private var flights: [Request: Flight] = [:]
    private var pending: [Request] = []
    private var running = 0

    init(cache: SecureArtworkMemoryCache, maximumConcurrentRequests: Int = 4, load: @escaping Loader) {
        self.cache = cache
        self.limit = max(1, maximumConcurrentRequests)
        self.respectsKnownMissing = true
        self.load = { request, _, _ in try await load(request) }
    }

    init(cache: SecureArtworkMemoryCache, maximumConcurrentRequests: Int = 4,
         respectsKnownMissing: Bool = true,
         loadWithGeneration: @escaping GenerationLoader) {
        self.cache = cache
        self.limit = max(1, maximumConcurrentRequests)
        self.respectsKnownMissing = respectsKnownMissing
        self.load = { request, generation, _ in try await loadWithGeneration(request, generation) }
    }

    init(cache: SecureArtworkMemoryCache, maximumConcurrentRequests: Int = 4,
         loadForPurpose: @escaping PurposeLoader) {
        self.cache = cache
        self.limit = max(1, maximumConcurrentRequests)
        self.respectsKnownMissing = true
        self.load = loadForPurpose
    }

    /// Whether this exact size is already in the shared cache (no request).
    func hasCachedImage(_ request: Request, generation: Int) -> Bool {
        cache.image(for: request.url, maximumPixelSize: request.maximumPixelSize, ifGeneration: generation) != nil
    }

    func preloadIfIdle(_ request: Request, generation: Int) async -> PreloadResult {
        guard limit > 1, PublicTMDBArtwork.asset(for: request.url) != nil else { return .skipped }
        do {
            _ = try await image(for: request, generation: generation, cachedAlternateSizes: [], purpose: .preload)
            return .ready
        } catch PreloadError.busy {
            return .busy
        } catch {
            return .skipped
        }
    }

    func image(for request: Request, generation: Int, cachedAlternateSizes: [Int] = []) async throws -> CGImage {
        do {
            return try await image(for: request, generation: generation, cachedAlternateSizes: cachedAlternateSizes, purpose: .display)
        } catch PreloadError.transportUnavailable {
            // A visible subscriber may have joined a restricted transfer just
            // before the path changed. Don't show a failure for that refusal.
            return try await image(for: request, generation: generation, cachedAlternateSizes: cachedAlternateSizes, purpose: .display)
        }
    }

    private func image(for request: Request, generation: Int, cachedAlternateSizes: [Int],
                       purpose: ArtworkLoadPurpose) async throws -> CGImage {
        try Task.checkCancellation()
        guard cache.generation == generation else { throw CancellationError() }
        if let image = cache.image(for: request.url, maximumPixelSize: request.maximumPixelSize,
                                   alternateSizes: cachedAlternateSizes, ifGeneration: generation) { return image }
        if respectsKnownMissing, cache.isKnownMissing(request.url, ifGeneration: generation) {
            throw URLError(.fileDoesNotExist)
        }

        let waiterID = UUID()
        let image: CGImage = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                guard !Task.isCancelled, cache.generation == generation else {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                adoptFlightGeneration(generation)
                if purpose == .preload && (running > 0 || !pending.isEmpty) {
                    continuation.resume(throwing: PreloadError.busy)
                    return
                }
                if flights[request] == nil {
                    flights[request] = Flight(generation: generation, purpose: purpose, waiters: [:])
                    pending.append(request)
                }
                flights[request]?.waiters[waiterID] = Waiter(continuation: continuation, alternateSizes: cachedAlternateSizes)
                startAvailableWork()
            }
        } onCancel: {
            Task { await self.cancelWaiter(waiterID, for: request) }
        }
        try Task.checkCancellation()
        guard cache.generation == generation else { throw CancellationError() }
        return image
    }

    func removeAll() {
        cache.removeAll()
        retireObsoleteRequests()
    }

    /// The online and saved-artwork pools share a cache but not a queue.
    /// Follow a cache clear without clearing another pool's fresh bitmaps.
    func retireObsoleteRequests() {
        adoptFlightGeneration(cache.generation)
    }

    private func adoptFlightGeneration(_ generation: Int) {
        guard flightGeneration != generation else { return }
        flightGeneration = generation
        let obsolete = flights.values
        flights.removeAll()
        pending.removeAll()
        for flight in obsolete {
            flight.worker?.cancel()
            for waiter in flight.waiters.values {
                waiter.continuation.resume(throwing: CancellationError())
            }
        }
        // Cancelled workers still own their slots until the transport or the
        // synchronous ImageIO call actually returns.
    }

    func waiterCount(for request: Request) -> Int {
        flights[request]?.waiters.count ?? 0
    }

    private func startAvailableWork() {
        // A worker can drain after another pool clears the shared cache,
        // even when no new artwork request has arrived in this pool.
        retireObsoleteRequests()
        while running < limit, !pending.isEmpty {
            let request = pending.removeFirst()
            guard var flight = flights[request] else { continue }
            if let exact = cache.image(for: request.url, maximumPixelSize: request.maximumPixelSize,
                                       ifGeneration: flight.generation) {
                flights[request] = nil
                for waiter in flight.waiters.values { waiter.continuation.resume(returning: exact) }
                continue
            }
            // A different-size request queued behind this URL's 404 doesn't
            // need another worker or a duplicate download.
            if respectsKnownMissing, cache.isKnownMissing(request.url, ifGeneration: flight.generation) {
                flights[request] = nil
                for waiter in flight.waiters.values {
                    waiter.continuation.resume(throwing: URLError(.fileDoesNotExist))
                }
                continue
            }
            // A compatible decode can finish while this request waits for a
            // slot. Only subscribers who allow that size can use it.
            for (id, waiter) in flight.waiters where !waiter.alternateSizes.isEmpty {
                guard let image = cache.image(for: request.url, maximumPixelSize: request.maximumPixelSize,
                                              alternateSizes: waiter.alternateSizes, ifGeneration: flight.generation)
                else { continue }
                flight.waiters.removeValue(forKey: id)
                waiter.continuation.resume(returning: image)
            }
            if flight.waiters.isEmpty {
                flights[request] = nil
                continue
            }
            running += 1
            let id = flight.id
            let generation = flight.generation
            let purpose = flight.purpose
            flight.worker = Task.detached(priority: purpose.priority) { [load] in
                let result: Result<CGImage, any Error>
                do {
                    try Task.checkCancellation()
                    let image = try await load(request, generation, purpose)
                    try Task.checkCancellation()
                    result = .success(image)
                } catch {
                    result = .failure(error)
                }
                await self.finish(request, id: id, result: result)
            }
            flights[request] = flight
        }
    }

    private func cancelWaiter(_ waiterID: UUID, for request: Request) {
        guard var flight = flights[request],
              let waiter = flight.waiters.removeValue(forKey: waiterID) else { return }
        if flight.waiters.isEmpty {
            flights[request] = nil
            if let worker = flight.worker {
                worker.cancel()
            } else {
                pending.removeAll { $0 == request }
            }
        } else {
            flights[request] = flight
        }
        waiter.continuation.resume(throwing: CancellationError())
    }

    private func finish(_ request: Request, id: UUID, result: Result<CGImage, any Error>) {
        running -= 1
        if let flight = flights[request], flight.id == id {
            flights[request] = nil
            switch result {
            case .success(let image):
                cache.store(image, for: request.url, maximumPixelSize: request.maximumPixelSize, ifGeneration: flight.generation)
            case .failure(let error) where (error as? URLError)?.code == .fileDoesNotExist:
                cache.rememberMissing(request.url, ifGeneration: flight.generation)
            case .failure:
                break
            }
            for waiter in flight.waiters.values {
                waiter.continuation.resume(with: result)
            }
        }
        startAvailableWork()
    }
}

/// Different layouts need independent bitmap sizes, but overlapping requests
/// for the same source should not each transfer its compressed body.
/// Called only inside the decoded pool's bounded worker slots.
actor SecureArtworkBodyPool<Body: Sendable> {
    private struct Key: Hashable, Sendable {
        let url: URL
        let generation: Int
    }

    private struct Flight {
        let id: UUID
        let worker: Task<Void, Never>
        var waiters: [UUID: CheckedContinuation<Body, any Error>]
    }

    private let cache: SecureArtworkMemoryCache
    private let load: @Sendable (URL, ArtworkLoadPurpose) async throws -> Body
    private var flights: [Key: Flight] = [:]
    private var retired: [UUID: CheckedContinuation<Body, any Error>] = [:]

    init(cache: SecureArtworkMemoryCache, load: @escaping @Sendable (URL) async throws -> Body) {
        self.cache = cache
        self.load = { url, _ in try await load(url) }
    }

    init(cache: SecureArtworkMemoryCache, loadForPurpose: @escaping @Sendable (URL, ArtworkLoadPurpose) async throws -> Body) {
        self.cache = cache
        self.load = loadForPurpose
    }

    func data(for url: URL, generation: Int, purpose: ArtworkLoadPurpose = .display) async throws -> Body {
        try Task.checkCancellation()
        guard cache.generation == generation else { throw CancellationError() }
        let key = Key(url: url, generation: generation)
        let waiterID = UUID()
        let data: Body = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                guard !Task.isCancelled, cache.generation == generation else {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                if flights[key] != nil {
                    flights[key]?.waiters[waiterID] = continuation
                    return
                }
                let flightID = UUID()
                let worker = Task.detached(priority: purpose.priority) { [weak self, load] in
                    let result: Result<Body, any Error>
                    do {
                        try Task.checkCancellation()
                        let body = try await load(url, purpose)
                        try Task.checkCancellation()
                        result = .success(body)
                    } catch {
                        result = .failure(error)
                    }
                    await self?.finish(key, flightID: flightID, result: result)
                }
                flights[key] = .init(id: flightID, worker: worker, waiters: [waiterID: continuation])
            }
        } onCancel: {
            Task { await self.cancel(key, waiterID: waiterID) }
        }
        try Task.checkCancellation()
        guard cache.generation == generation else { throw CancellationError() }
        return data
    }

    func waiterCount(for url: URL, generation: Int) -> Int {
        flights[Key(url: url, generation: generation)]?.waiters.count ?? 0
    }

    private func cancel(_ key: Key, waiterID: UUID) {
        guard var flight = flights[key], let waiter = flight.waiters.removeValue(forKey: waiterID) else { return }
        if flight.waiters.isEmpty {
            flights[key] = nil
            // Do not release the last decoded worker's slot until its
            // canceled transport actually exits.
            retired[flight.id] = waiter
            flight.worker.cancel()
        } else {
            flights[key] = flight
            waiter.resume(throwing: CancellationError())
        }
    }

    private func finish(_ key: Key, flightID: UUID, result: Result<Body, any Error>) {
        if let waiter = retired.removeValue(forKey: flightID) {
            waiter.resume(throwing: CancellationError())
            return
        }
        guard let flight = flights[key], flight.id == flightID else { return }
        flights[key] = nil
        let current = cache.generation == key.generation
        for waiter in flight.waiters.values {
            if current { waiter.resume(with: result) }
            else { waiter.resume(throwing: CancellationError()) }
        }
    }
}
