import CryptoKit
import Foundation

private enum OMDbResponseLimits {
    /// OMDb's public search contract returns ten titles per page. Refusing a
    /// larger provider payload keeps one rating-sorted page from becoming an
    /// attacker-controlled per-ID request fan-out.
    static let searchItems = 10
    static let enrichedSearchItems = 10
    static let seasonEpisodes = 256
    static let totalResults = 10_000_000
    static let episodeNumber = 10_000
    static let runtimeMinutes = 100_000
}

enum OMDbRequestIdentityPolicy {
    /// Length-prefix and Base64-encode every UTF-8 component rather than
    /// joining raw values with query delimiters. Encoding the bytes is
    /// important because Swift `String` equality treats canonically equivalent
    /// Unicode sequences as equal even when their request bytes differ. For
    /// example, neither `x&type=movie` nor reordered combining marks may alias
    /// a distinct URL request.
    static func cacheKey(for parameters: [String: String]) -> String {
        parameters
            .sorted { lhs, rhs in
                if lhs.key == rhs.key { return lhs.value < rhs.value }
                return lhs.key < rhs.key
            }
            .map { key, value in
                "\(encodedComponent(key))\(encodedComponent(value))"
            }
            .joined(separator: "|")
    }

    private static func encodedComponent(_ value: String) -> String {
        let bytes = Data(value.utf8)
        return "\(bytes.count):\(bytes.base64EncodedString())"
    }
}

enum OMDbRetryAfterPolicy {
    static let fallbackCooldown: Duration = .seconds(1)
    static let maximumCooldown: Duration = .seconds(60)
    private static let maximumCooldownSeconds = 60.0

    static func cooldown(from header: String?, now: Date = Date()) -> Duration {
        guard let header = header?.trimmingCharacters(in: .whitespacesAndNewlines),
              !header.isEmpty else {
            return fallbackCooldown
        }

        if let seconds = Double(header), seconds.isFinite, seconds >= 0 {
            return duration(forSeconds: seconds)
        }

        for format in [
            "EEE',' dd MMM yyyy HH':'mm':'ss zzz",
            "EEEE',' dd-MMM-yy HH':'mm':'ss zzz",
            "EEE MMM d HH':'mm':'ss yyyy",
        ] {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = TimeZone(secondsFromGMT: 0)
            formatter.dateFormat = format
            if let retryDate = formatter.date(from: header) {
                let seconds = max(0, retryDate.timeIntervalSince(now))
                guard seconds.isFinite else { return maximumCooldown }
                return duration(forSeconds: seconds)
            }
        }

        return fallbackCooldown
    }

    /// Clamp in floating-point space before converting to `Int64`. A remote
    /// header such as `1e300` is finite and parseable, but converting its raw
    /// millisecond value directly would overflow and terminate the process.
    private static func duration(forSeconds seconds: Double) -> Duration {
        let boundedSeconds = min(max(0, seconds), maximumCooldownSeconds)
        return .milliseconds(Int64((boundedSeconds * 1_000).rounded(.up)))
    }
}

private struct OMDbRateLimitedResponse: Error, Sendable {
    let statusCode: Int
    let sanitizedBody: String
}

enum OMDbCuratedHydrationPolicy {
    /// Discover already publishes a complete, versioned snapshot before its
    /// first suspension point. Hydrate only the first viewport-sized prefix so
    /// a cold row needs one bounded OMDb wave instead of two, while the
    /// remaining cards keep their validated bundled metadata and artwork.
    static let maximumVisiblePrefix = 4

    static func prefixCount(for itemCount: Int) -> Int {
        min(max(0, itemCount), maximumVisiblePrefix)
    }
}

enum OMDbSeasonEnumerationPolicy {
    /// OMDb exposes one request per season and accepts `totalSeasons` as text.
    /// One hundred preserves long-running legitimate series while placing a
    /// hard ceiling on allocation, task creation, and network fan-out.
    static let maximumSeasons = 100

    static func boundedTotal(from rawValue: String?) -> Int {
        guard let rawValue,
              let parsed = Int(rawValue.trimmingCharacters(in: .whitespacesAndNewlines)),
              parsed > 0 else {
            return 0
        }
        return min(parsed, maximumSeasons)
    }
}

enum OMDbDiskCachePruningPolicy {
    static let ttl: TimeInterval = 24 * 60 * 60
    static let entryLimit = 512
    static let maximumEntryBytes = HTTPResponseBudget.metadataProvider + 1_024
    static let maximumTotalBytes = 64 * 1_024 * 1_024
    static let maximumMemoryBytes = 16 * 1_024 * 1_024

    static func shouldRemoveFile(
        fileSize: Int?,
        modificationDate: Date?,
        now: Date
    ) -> Bool {
        guard let fileSize,
              fileSize >= 0,
              fileSize <= maximumEntryBytes,
              let modificationDate else {
            return true
        }
        return now.timeIntervalSince(modificationDate) >= ttl
    }

    /// Returns how many oldest entries must be removed to satisfy both the
    /// count and aggregate disk budgets. Inputs must be ordered oldest first.
    static func oldestVictimCount(
        fileSizes: [Int],
        entryLimit: Int = OMDbDiskCachePruningPolicy.entryLimit,
        maximumTotalBytes: Int = OMDbDiskCachePruningPolicy.maximumTotalBytes
    ) -> Int {
        var remainingCount = fileSizes.count
        var remainingBytes = fileSizes.reduce(into: Int64(0)) { total, size in
            total += Int64(max(0, size))
        }
        var victimCount = 0

        while victimCount < fileSizes.count,
              remainingCount > entryLimit || remainingBytes > Int64(maximumTotalBytes) {
            remainingBytes -= Int64(max(0, fileSizes[victimCount]))
            remainingCount -= 1
            victimCount += 1
        }
        return victimCount
    }
}

/// Projects successful response JSON into a persistence-safe form while
/// retaining the same object shape required by endpoint-specific Decodable
/// models. The raw response remains available to the current request, but a
/// provider that reflects credentials or its request URL cannot make those
/// values durable on disk.
struct OMDbDiskCacheProjection: Sendable {
    let apiKey: String
    let requestURL: String

    func dataForPersistence(from data: Data) -> Data? {
        guard let object = try? JSONSerialization.jsonObject(with: data),
              JSONSerialization.isValidJSONObject(object) else {
            return nil
        }
        let projected = projectedJSONValue(object)
        guard JSONSerialization.isValidJSONObject(projected) else { return nil }
        return try? JSONSerialization.data(withJSONObject: projected)
    }

    private func projectedJSONValue(_ value: Any) -> Any {
        if let dictionary = value as? [String: Any] {
            var projected: [String: Any] = [:]
            projected.reserveCapacity(dictionary.count)
            for (key, value) in dictionary {
                projected[projectedString(key)] = projectedJSONValue(value)
            }
            return projected
        }
        if let array = value as? [Any] {
            return array.map(projectedJSONValue)
        }
        guard let string = value as? String else { return value }
        return projectedString(string)
    }

    private func projectedString(_ string: String) -> String {
        var projected = string
        if !requestURL.isEmpty {
            projected = projected.replacingOccurrences(
                of: requestURL,
                with: "<redacted-request-url>"
            )
        }
        if !apiKey.isEmpty {
            projected = projected.replacingOccurrences(of: apiKey, with: "REDACTED")
        }
        return OMDbErrorRedactionPolicy.sanitized(projected)
    }
}

/// Cancellation-aware keyed single-flight for raw provider responses. Every
/// caller owns an independent waiter; leaving one waiter never cancels shared
/// work, while the final waiter leaving cancels the underlying request. A
/// successful flight runs `didSucceed` before any waiter resumes, so a canceled
/// initiating view cannot prevent a still-observed response from warming cache.
actor OMDbResponseSingleFlight {
    private struct Flight {
        let id: UUID
        let task: Task<Data, Error>
        var waiters: [UUID: CheckedContinuation<Data, Error>]
    }

    private var flights: [String: Flight] = [:]

    func waiterCount(for key: String) -> Int {
        flights[key]?.waiters.count ?? 0
    }

    func value(
        for key: String,
        operation: @escaping @Sendable () async throws -> Data,
        didSucceed: @escaping @Sendable (Data) async -> Void = { _ in }
    ) async throws -> Data {
        try Task.checkCancellation()

        let waiterID = UUID()
        let flightID: UUID
        if let running = flights[key] {
            flightID = running.id
        } else {
            let id = UUID()
            let task = Task<Data, Error> { try await operation() }
            flights[key] = Flight(id: id, task: task, waiters: [:])
            flightID = id

            Task { [weak self] in
                let result = await task.result
                await self?.complete(
                    key: key,
                    flightID: id,
                    result: result,
                    didSucceed: didSucceed
                )
            }
        }

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                guard var flight = flights[key], flight.id == flightID else {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                flight.waiters[waiterID] = continuation
                flights[key] = flight
                if Task.isCancelled {
                    Task { self.cancelWaiter(key: key, flightID: flightID, waiterID: waiterID) }
                }
            }
        } onCancel: {
            Task { await self.cancelWaiter(key: key, flightID: flightID, waiterID: waiterID) }
        }
    }

    private func complete(
        key: String,
        flightID: UUID,
        result: Result<Data, Error>,
        didSucceed: @escaping @Sendable (Data) async -> Void
    ) async {
        guard let flight = flights[key], flight.id == flightID else { return }

        if case .success(let data) = result {
            await didSucceed(data)
        }

        guard let completed = flights[key], completed.id == flightID else { return }
        flights[key] = nil
        for continuation in completed.waiters.values {
            continuation.resume(with: result)
        }
    }

    private func cancelWaiter(key: String, flightID: UUID, waiterID: UUID) {
        guard var flight = flights[key], flight.id == flightID,
              let continuation = flight.waiters.removeValue(forKey: waiterID) else {
            return
        }

        continuation.resume(throwing: CancellationError())
        if flight.waiters.isEmpty {
            flights[key] = nil
            flight.task.cancel()
        } else {
            flights[key] = flight
        }
    }
}

/// A process-wide request gate keeps Discover's concurrently loaded rows from
/// multiplying into an unbounded OMDb fan-out. It is shared by every provider
/// instance created by Search, Discover, and Detail. A server-directed cooldown
/// applies globally, including callers that were already queued behind another
/// request, instead of letting every row independently re-hit a 429 response.
actor OMDbRequestGate {
    static let shared = OMDbRequestGate(limit: 4)

    private struct Waiter {
        let id: UUID
        let continuation: CheckedContinuation<Void, Error>
    }

    private let limit: Int
    private var active = 0
    private var waiters: [Waiter] = []
    private let clock = ContinuousClock()
    private var cooldownUntil: ContinuousClock.Instant?

    init(limit: Int) {
        self.limit = max(1, limit)
    }

    func withPermit<T: Sendable>(
        _ operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        try await acquire()
        defer { release() }
        try Task.checkCancellation()
        try await waitForCooldown()
        return try await operation()
    }

    func registerCooldown(_ duration: Duration) {
        guard duration > .zero else { return }
        let proposed = clock.now + min(duration, OMDbRetryAfterPolicy.maximumCooldown)
        if let cooldownUntil {
            self.cooldownUntil = max(cooldownUntil, proposed)
        } else {
            cooldownUntil = proposed
        }
    }

    private func acquire() async throws {
        try Task.checkCancellation()
        if active < limit {
            active += 1
            return
        }

        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                waiters.append(Waiter(id: id, continuation: continuation))
            }
        } onCancel: {
            Task { await self.cancelWaiter(id: id) }
        }
    }

    private func cancelWaiter(id: UUID) {
        guard let index = waiters.firstIndex(where: { $0.id == id }) else { return }
        let waiter = waiters.remove(at: index)
        waiter.continuation.resume(throwing: CancellationError())
    }

    private func release() {
        while !waiters.isEmpty {
            let waiter = waiters.removeFirst()
            waiter.continuation.resume()
            return
        }
        active = max(0, active - 1)
    }

    private func waitForCooldown() async throws {
        while let cooldownUntil, cooldownUntil > clock.now {
            try await clock.sleep(until: cooldownUntil, tolerance: .milliseconds(5))
            try Task.checkCancellation()
        }
        cooldownUntil = nil
    }
}

/// Successful OMDb payloads remove the expensive per-ID cold path after
/// relaunch. Persistence uses a credential-aware JSON projection, while an
/// in-memory in-flight map coalesces duplicate row loads.
actor OMDbSharedResponseStore {
    static let shared = OMDbSharedResponseStore()

    private struct Entry {
        let data: Data
        let fetchedAt: Date
        var lastAccess: UInt64
    }

    private struct DiskEntry: Codable {
        let fetchedAt: Date
        let data: Data
    }

    private let ttl = OMDbDiskCachePruningPolicy.ttl
    private let entryLimit: Int
    private let maximumMemoryBytes: Int
    private let maximumTotalBytes: Int
    private let configuredDirectoryURL: URL?
    private var entries: [String: Entry] = [:]
    private let singleFlight = OMDbResponseSingleFlight()
    private var accessCounter: UInt64 = 0
    private(set) var retainedMemoryBytes = 0
    private var removedLegacyUnprojectedCache = false

    init(
        directoryURL: URL? = nil,
        entryLimit: Int = OMDbDiskCachePruningPolicy.entryLimit,
        maximumMemoryBytes: Int = OMDbDiskCachePruningPolicy.maximumMemoryBytes,
        maximumTotalBytes: Int = OMDbDiskCachePruningPolicy.maximumTotalBytes
    ) {
        self.configuredDirectoryURL = directoryURL
        self.entryLimit = max(1, entryLimit)
        self.maximumMemoryBytes = max(1, maximumMemoryBytes)
        self.maximumTotalBytes = max(1, maximumTotalBytes)
    }

    var memoryEntryCount: Int { entries.count }

    func data(
        for requestKey: String,
        persistenceProjection: OMDbDiskCacheProjection? = nil,
        refreshCachedValue: Bool = false,
        maximumAge: TimeInterval? = nil,
        fetch: @escaping @Sendable () async throws -> Data
    ) async throws -> Data {
        try Task.checkCancellation()
        let now = Date()
        let ttl = min(self.ttl, maximumAge ?? self.ttl)
        if !refreshCachedValue {
            if var entry = entries[requestKey], now.timeIntervalSince(entry.fetchedAt) < ttl {
                accessCounter &+= 1
                entry.lastAccess = accessCounter
                entries[requestKey] = entry
                return entry.data
            }
            removeMemoryEntry(for: requestKey)

            if let diskEntry = loadFromDisk(requestKey: requestKey),
               now.timeIntervalSince(diskEntry.fetchedAt) < ttl {
                storeInMemory(diskEntry.data, fetchedAt: diskEntry.fetchedAt, requestKey: requestKey)
                return diskEntry.data
            }
        }

        let data = try await singleFlight.value(for: requestKey, operation: fetch) { [weak self] data in
            await self?.storeSuccessfulResponse(
                data,
                requestKey: requestKey,
                persistenceProjection: persistenceProjection
            )
        }
        try Task.checkCancellation()
        return data
    }

    func remove(requestKey: String) {
        removeMemoryEntry(for: requestKey)
        if let url = fileURL(for: requestKey) {
            try? FileManager.default.removeItem(at: url)
        }
    }

    private func storeSuccessfulResponse(
        _ data: Data,
        requestKey: String,
        persistenceProjection: OMDbDiskCacheProjection?
    ) {
        let fetchedAt = Date()
        storeInMemory(data, fetchedAt: fetchedAt, requestKey: requestKey)
        let persistedData: Data?
        if let persistenceProjection {
            persistedData = persistenceProjection.dataForPersistence(from: data)
        } else {
            persistedData = data
        }
        if let persistedData {
            persist(DiskEntry(fetchedAt: fetchedAt, data: persistedData), requestKey: requestKey)
        }
        pruneDiskIfNeeded()
    }

    private func storeInMemory(_ data: Data, fetchedAt: Date, requestKey: String) {
        removeMemoryEntry(for: requestKey)
        guard data.count <= maximumMemoryBytes else { return }
        accessCounter &+= 1
        entries[requestKey] = Entry(
            data: data,
            fetchedAt: fetchedAt,
            lastAccess: accessCounter
        )
        retainedMemoryBytes += data.count
        trimMemoryIfNeeded()
    }

    private func removeMemoryEntry(for requestKey: String) {
        guard let removed = entries.removeValue(forKey: requestKey) else { return }
        retainedMemoryBytes = max(0, retainedMemoryBytes - removed.data.count)
    }

    private func trimMemoryIfNeeded() {
        guard entries.count > entryLimit || retainedMemoryBytes > maximumMemoryBytes else { return }
        let victims = entries.sorted { $0.value.lastAccess < $1.value.lastAccess }
        for (key, _) in victims {
            guard entries.count > entryLimit || retainedMemoryBytes > maximumMemoryBytes else { break }
            removeMemoryEntry(for: key)
        }
    }

    private var directoryURL: URL? {
        if let configuredDirectoryURL { return configuredDirectoryURL }
        guard let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else {
            return nil
        }
        let root = caches.appendingPathComponent("VPStudio", isDirectory: true)
        if !removedLegacyUnprojectedCache {
            removedLegacyUnprojectedCache = true
            try? FileManager.default.removeItem(
                at: root.appendingPathComponent("OMDbMetadata-v1", isDirectory: true)
            )
        }
        return root.appendingPathComponent("OMDbMetadata-v2", isDirectory: true)
    }

    private func fileURL(for requestKey: String) -> URL? {
        let digest = SHA256.hash(data: Data(requestKey.utf8))
            .map { String(format: "%02x", $0) }
            .joined()
        return directoryURL?.appendingPathComponent("\(digest).json", isDirectory: false)
    }

    private func loadFromDisk(requestKey: String) -> DiskEntry? {
        guard let url = fileURL(for: requestKey),
              let data = try? Data(contentsOf: url, options: [.mappedIfSafe]),
              data.count <= OMDbDiskCachePruningPolicy.maximumEntryBytes else {
            return nil
        }
        guard let entry = try? JSONDecoder().decode(DiskEntry.self, from: data) else {
            try? FileManager.default.removeItem(at: url)
            return nil
        }
        if Date().timeIntervalSince(entry.fetchedAt) >= ttl {
            try? FileManager.default.removeItem(at: url)
            return nil
        }
        return entry
    }

    private func persist(_ entry: DiskEntry, requestKey: String) {
        guard let directoryURL, let url = fileURL(for: requestKey),
              let data = try? JSONEncoder().encode(entry),
              data.count <= OMDbDiskCachePruningPolicy.maximumEntryBytes else {
            return
        }
        do {
            try FileManager.default.createDirectory(
                at: directoryURL,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            try data.write(to: url, options: [.atomic, .completeFileProtectionUnlessOpen])
        } catch {
            // Disk cache failure is non-fatal; the validated in-memory entry remains usable.
        }
    }

    private func pruneDiskIfNeeded(now: Date = Date()) {
        guard let directoryURL else { return }
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: directoryURL,
            includingPropertiesForKeys: [
                .contentModificationDateKey,
                .fileSizeKey,
                .isRegularFileKey,
            ],
            options: [.skipsHiddenFiles]
        ) else { return }
        var eligibleEntries: [(url: URL, modifiedAt: Date, fileSize: Int)] = []
        for url in urls {
            let values = try? url.resourceValues(forKeys: [
                .contentModificationDateKey,
                .fileSizeKey,
                .isRegularFileKey,
            ])
            let shouldRemove = url.pathExtension.lowercased() != "json"
                || values?.isRegularFile != true
                || OMDbDiskCachePruningPolicy.shouldRemoveFile(
                    fileSize: values?.fileSize,
                    modificationDate: values?.contentModificationDate,
                    now: now
                )
            if shouldRemove {
                try? FileManager.default.removeItem(at: url)
            } else if let modifiedAt = values?.contentModificationDate,
                      let fileSize = values?.fileSize {
                eligibleEntries.append((url, modifiedAt, fileSize))
            }
        }

        let sorted = eligibleEntries.sorted {
            $0.modifiedAt < $1.modifiedAt
        }
        let victimCount = OMDbDiskCachePruningPolicy.oldestVictimCount(
            fileSizes: sorted.map(\.fileSize),
            entryLimit: entryLimit,
            maximumTotalBytes: maximumTotalBytes
        )
        for entry in sorted.prefix(victimCount) {
            try? FileManager.default.removeItem(at: entry.url)
        }
    }
}

/// OMDb keys rejected in this app session, remembered by a fingerprint of the
/// key (never the key) and the URL session it was used on. A rejected key is
/// not sent again for every title, and Settings warns that it was refused.
/// Memory only: a new launch, or a changed key, asks OMDb again.
final class OMDbKeyRejections: @unchecked Sendable {
    static let shared = OMDbKeyRejections()
    private final class Entry {
        weak var session: URLSession?
        var fingerprints: Set<String> = []
        init(_ session: URLSession) { self.session = session }
    }
    private let lock = NSLock()
    private var entries: [ObjectIdentifier: Entry] = [:]

    func record(_ fingerprint: String, on session: URLSession) {
        lock.withLock {
            let id = ObjectIdentifier(session)
            if entries[id]?.session !== session { entries[id] = Entry(session) }
            entries[id]?.fingerprints.insert(fingerprint)
        }
    }

    func contains(_ fingerprint: String, on session: URLSession) -> Bool {
        lock.withLock {
            guard let entry = entries[ObjectIdentifier(session)], entry.session === session else { return false }
            return entry.fingerprints.contains(fingerprint)
        }
    }
}

actor OMDbService: MetadataProvider {
    nonisolated var supportsEarlyTitleResults: Bool { true }
    nonisolated let capabilities = MetadataProviderCapabilities(
        suppliesIMDbRatings: true,
        supportsYearFiltering: true,
        // OMDb has no genre/date-range/language discover endpoint. Its featured
        // snapshot can use those values as hints, but UI must not promise exact filters.
        supportsGenreFiltering: false,
        supportsReleaseDateRangeFiltering: false,
        supportsOriginalLanguageFiltering: false,
        acceptsLegacyNumericIdentifiers: false,
        supportsPersonCreditSearch: false,
        discoverySemantics: .curatedSnapshot,
        artworkCoverage: .posterOnly
    )

    private static let defaultSession: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        _ = configuration.gated(.metadata)
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 90
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        return URLSession(configuration: configuration)
    }()

    private static let defaultBaseURL = "https://www.omdbapi.com/"
    private let apiKey: String
    private let baseURL: String
    private let session: URLSession
    private let usesPersistentSharedCache: Bool
    private let requestGate: OMDbRequestGate
    private let localSingleFlight = OMDbResponseSingleFlight()

    init(
        apiKey: String,
        includesPaidArtwork: Bool = false,
        session: URLSession? = nil,
        requestGate: OMDbRequestGate = .shared
    ) {
        // Kept as a source-compatible argument while Settings migrates away
        // from the former expanded-artwork promise. OMDb title/search payloads
        // are poster-only; no undocumented backdrop fields are trusted.
        _ = includesPaidArtwork
        self.init(apiKey: apiKey, session: session, requestGate: requestGate, baseURL: Self.defaultBaseURL,
                  usesPersistentSharedCache: session == nil)
    }

    #if DEBUG
    /// QA only: the Settings key check against an accepted loopback mock
    /// (`QALoopbackServiceOverride`). Its answers never enter the shared cache.
    init(apiKey: String, session: URLSession?, qaMockBaseURL: URL) {
        let base = qaMockBaseURL.absoluteString
        self.init(apiKey: apiKey, session: session, requestGate: OMDbRequestGate(limit: 1),
                  baseURL: base.hasSuffix("/") ? base : base + "/", usesPersistentSharedCache: false)
    }
    #endif

    private init(apiKey: String, session: URLSession?, requestGate: OMDbRequestGate, baseURL: String,
                 usesPersistentSharedCache: Bool) {
        self.apiKey = apiKey
        self.baseURL = baseURL
        self.usesPersistentSharedCache = usesPersistentSharedCache
        self.session = session ?? Self.defaultSession
        self.requestGate = requestGate
    }

    func search(query: String, type: MediaType?, page: Int = 1) async throws -> MetadataSearchResult {
        try await search(query: query, type: type, page: page, year: nil, language: nil)
    }

    func search(
        query: String,
        type: MediaType?,
        page: Int = 1,
        year: Int? = nil,
        language: String? = nil
    ) async throws -> MetadataSearchResult {
        let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedQuery.isEmpty else {
            return MetadataSearchResult(items: [], page: page, totalPages: 1, totalResults: 0)
        }

        var params = [
            "s": trimmedQuery,
            "page": String(max(1, page)),
        ]
        if let type {
            params["type"] = type.omdbType
        }
        if let year {
            params["y"] = String(year)
        }

        do {
            let response: OMDbSearchResponse = try await request(params: params)
            let totalResults = min(
                max(0, Int(response.totalResults ?? "") ?? response.search.count),
                OMDbResponseLimits.totalResults
            )
            let totalPages = max(1, Int(ceil(Double(totalResults) / 10.0)))
            // OMDb search already returns stable IMDb identity, title, year, type,
            // and poster. Do not turn one user search into N blocking title-detail
            // requests just to populate ratings. Detail is fetched when a title is
            // opened; rating-dependent Discover filters opt into bounded enrichment.
            let items = response.search
                .prefix(OMDbResponseLimits.searchItems)
                .compactMap(\.mediaPreview)
            return MetadataSearchResult(
                items: items,
                page: max(1, page),
                totalPages: totalPages,
                totalResults: totalResults
            )
        } catch OMDbError.notFound {
            return MetadataSearchResult(items: [], page: max(1, page), totalPages: 1, totalResults: 0)
        }
    }

    func getDetail(id: String, type: MediaType) async throws -> MediaItem {
        let normalizedID = id.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if ["tmdb-", "movie-tmdb-", "series-tmdb-"].contains(where: { normalizedID.hasPrefix($0) }),
           MetadataProviderIdentifierPolicy.tmdbID(from: id) != nil {
            throw MetadataProviderIdentifierPolicy.unsupportedIdentifierError(id)
        }
        let response: OMDbTitleResponse
        if let imdbID = Self.imdbID(from: id) {
            response = try await request(params: ["i": imdbID, "plot": "full"])
            try Task.checkCancellation()
            guard response.normalizedIMDbID == imdbID,
                  MediaType(omdbType: response.type) == type else {
                throw OMDbError.invalidResponse
            }
        } else {
            guard let lookup = OMDbTitleLookupPolicy.titleLookup(from: id) else { throw OMDbError.notFound }
            var params = ["t": lookup.title, "type": type.omdbType, "plot": "full"]
            if let year = lookup.year {
                params["y"] = String(year)
            }
            response = try await request(params: params)
        }
        try Task.checkCancellation()
        return response.mediaItem(fallbackType: type)
    }

    /// IMDb, Rotten Tomatoes and Metacritic for one IMDb title. Uses the same
    /// request as `getDetail`, so an opened title is normally served from cache.
    func getExternalRatings(imdbID: String) async throws -> TitleExternalRatings {
        guard let imdbID = Self.imdbID(from: imdbID) else { throw OMDbError.notFound }
        let response: OMDbTitleResponse = try await request(params: ["i": imdbID, "plot": "full"])
        try Task.checkCancellation()
        guard response.normalizedIMDbID == imdbID else { throw OMDbError.invalidResponse }
        return response.externalRatings
    }

    func getTrending(type: MediaType, timeWindow: TrendingWindow = .week, page: Int = 1) async throws -> MetadataSearchResult {
        try await curatedResult(
            seedItems: OMDbDiscoveryCatalog.trendingPreviews(for: type),
            type: type,
            page: page
        )
    }

    func getCategory(_ category: MediaCategory, type: MediaType, page: Int = 1) async throws -> MetadataSearchResult {
        try await curatedResult(
            seedItems: OMDbDiscoveryCatalog.previews(for: category, type: type),
            type: type,
            page: page
        )
    }

    func discover(type: MediaType, filters: DiscoverFilters) async throws -> MetadataSearchResult {
        let query = OMDbDiscoveryCatalog.query(for: filters.genreId, type: type)
        let result = try await search(query: query, type: type, page: filters.page, year: filters.year, language: filters.language)
        let requiresIMDbRatings = filters.minRating != nil
            || filters.sortBy == .ratingAsc
            || filters.sortBy == .ratingDesc
        let candidates = requiresIMDbRatings
            ? try await enrichedSearchPreviews(from: result.items, fallbackType: type)
            : result.items
        let filteredItems = candidates.filter { item in
            Self.matchesMinimumRating(item, minRating: filters.minRating)
                && Self.matchesReleaseWindow(
                    item,
                    releaseDateGte: filters.releaseDateGte,
                    releaseDateLte: filters.releaseDateLte
                )
        }
        return MetadataSearchResult(
            items: MetadataSearchResultSortPolicy.sort(filteredItems, by: filters.sortBy),
            page: result.page,
            totalPages: result.totalPages,
            totalResults: result.totalResults
        )
    }

    func getGenres(type: MediaType) async throws -> [Genre] {
        OMDbDiscoveryCatalog.genres(for: type)
    }

    private static func matchesMinimumRating(_ item: MediaPreview, minRating: Double?) -> Bool {
        guard let minRating else { return true }
        guard let rating = item.imdbRating else { return false }
        return rating >= minRating
    }

    private static func matchesReleaseWindow(
        _ item: MediaPreview,
        releaseDateGte: String?,
        releaseDateLte: String?
    ) -> Bool {
        let minYear = releaseDateGte.flatMap(Self.yearPrefix)
        let maxYear = releaseDateLte.flatMap(Self.yearPrefix)
        guard minYear != nil || maxYear != nil else { return true }
        guard let itemYear = item.year else { return false }
        if let minYear, itemYear < minYear { return false }
        if let maxYear, itemYear > maxYear { return false }
        return true
    }

    private static func yearPrefix(from dateString: String) -> Int? {
        let trimmed = dateString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 4 else { return nil }
        return Int(trimmed.prefix(4))
    }

    func getSeasons(id: String, type: MediaType) async throws -> [Season] {
        guard let detail = try await seriesDetail(for: id, type: type) else { return [] }
        let isParent = detail.normalizedIMDbID == YAWFEpisodeGuide.parentIMDb
        let requested = Self.imdbID(from: id)
        if isParent || requested == YAWFEpisodeGuide.parentIMDb {
            guard isParent, requested == nil || requested == YAWFEpisodeGuide.parentIMDb,
                  MediaType(omdbType: detail.type) == .series else { throw OMDbError.invalidResponse }
        }
        let reported = OMDbSeasonEnumerationPolicy.boundedTotal(from: detail.totalSeasons)
        let totalSeasons = isParent ? min(reported, YAWFEpisodeGuide.parentSeasons) : reported
        guard totalSeasons > 0 else { return [] }

        var seasons: [Season] = []
        seasons.reserveCapacity(totalSeasons)
        for season in 1...totalSeasons {
            seasons.append(Season(
                id: season,
                seasonNumber: season,
                name: "Season \(season)",
                overview: nil,
                posterPath: detail.poster.validOMDbArtworkPath,
                // Episode lists are fetched lazily when the user opens a season.
                // OMDb has no batch catalog endpoint, so eager counts would turn
                // one detail load into one request per reported season.
                episodeCount: 0,
                airDate: nil
            ))
        }
        guard isParent, reported == YAWFEpisodeGuide.parentSeasons else { return seasons }
        do {
            let child = YAWFEpisodeGuide.sequelIMDb
            guard let sequel = try await seriesDetail(for: child, type: .series),
                  sequel.normalizedIMDbID == child, MediaType(omdbType: sequel.type) == .series,
                  let raw = sequel.totalSeasons, let count = Int(raw),
                  (1...(OMDbSeasonEnumerationPolicy.maximumSeasons - reported)).contains(count) else { return seasons }
            for number in 1...count {
                let source = Season(id: number, seasonNumber: number, name: "",
                    posterPath: sequel.poster.validOMDbArtworkPath, episodeCount: 0)
                seasons.append(YAWFEpisodeGuide.appendedSeason(source, id: reported + number))
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            // A missing second show must not take down the original guide.
            try Task.checkCancellation()
        }
        return seasons
    }

    func getEpisodes(id: String, type: MediaType, season: Int) async throws -> [Episode] {
        guard (1...OMDbSeasonEnumerationPolicy.maximumSeasons).contains(season) else { return [] }
        guard let imdbID = try await seriesIMDbID(for: id, type: type) else { return [] }
        let sequel = YAWFEpisodeGuide.sequelSeason(mediaID: imdbID, season: season)
        if sequel != nil {
            // A cold Search/Resume can arrive before the season picker.
            let guide = try await getSeasons(id: imdbID, type: type)
            guard guide.contains(where: { $0.seasonNumber == season }) else { throw OMDbError.invalidResponse }
        }
        let sourceID = sequel == nil ? imdbID : YAWFEpisodeGuide.sequelIMDb
        let sourceSeason = sequel ?? season
        let params = ["i": sourceID, "Season": String(sourceSeason)]
        let isExplicitRefresh = EpisodeCatalogReadPolicy.freshSeason == season
        var response: OMDbSeasonResponse = try await request(params: params, refreshCachedValue: isExplicitRefresh)
        var rows = Self.episodeRows(response, sourceID: sourceID, sourceSeason: sourceSeason)
        // Replies are kept for a day, which hides a new weekly episode. An
        // airing season is read again once its reply is older than the bound;
        // a younger reply answers this without a request. If the new read is
        // late or fails, the list already in hand stays.
        if sequel == nil, !isExplicitRefresh, EpisodeListFreshness.isAiring(rows) {
            let newer: OMDbSeasonResponse? = await optionalCatalogLookup(budget: .seconds(2)) { [self] in
                try? await request(params: params, maximumAge: EpisodeListFreshness.airingLifetime)
            }
            try Task.checkCancellation()
            if let newer {
                let newerRows = Self.episodeRows(newer, sourceID: sourceID, sourceSeason: sourceSeason)
                if !newerRows.isEmpty { (response, rows) = (newer, newerRows) }
            }
        }
        guard let sequel else { return rows }
        guard response.season == String(sequel), !response.truncated, rows.count == response.episodes.count,
              let display = YAWFEpisodeGuide.appendedEpisodes(rows, displaySeason: season,
                parentID: Self.omdbMediaID(imdbID: imdbID, type: .series)) else { throw OMDbError.invalidResponse }
        return display
    }

    private static func episodeRows(_ response: OMDbSeasonResponse, sourceID: String, sourceSeason: Int) -> [Episode] {
        response.episodes.compactMap { episode in
            guard let episodeNumber = Int(episode.episode ?? ""),
                  (1...OMDbResponseLimits.episodeNumber).contains(episodeNumber) else {
                return nil
            }
            let mediaID = Self.omdbMediaID(imdbID: sourceID, type: .series)
            let episodeID = episode.imdbID.validIMDbID
                .map { Self.omdbEpisodeID(imdbID: $0) }
                ?? Self.omdbSeasonEpisodeID(seriesIMDbID: sourceID, season: sourceSeason, episode: episodeNumber)
            return Episode(
                id: episodeID,
                mediaId: mediaID,
                seasonNumber: sourceSeason,
                episodeNumber: episodeNumber,
                title: episode.title.nilIfPlaceholder,
                overview: nil,
                airDate: episode.released.nilIfPlaceholder,
                stillPath: nil,
                runtime: nil
            )
        }
    }

    private func seriesDetail(for id: String, type: MediaType) async throws -> OMDbTitleResponse? {
        guard type == .series else { return nil }
        if let imdbID = Self.imdbID(from: id) {
            // Keep the request shape identical to getDetail. The full response
            // already contains totalSeasons, so Detail -> seasons becomes a
            // response-cache hit instead of a second cold network request.
            return try await request(params: ["i": imdbID, "plot": "full"])
        }

        guard let lookup = OMDbTitleLookupPolicy.titleLookup(from: id) else { return nil }
        var params = [
            "t": lookup.title,
            "type": type.omdbType,
            "plot": "full",
        ]
        if let year = lookup.year {
            params["y"] = String(year)
        }
        return try await request(params: params)
    }

    private func seriesIMDbID(for id: String, type: MediaType) async throws -> String? {
        guard type == .series else { return nil }
        if let imdbID = Self.imdbID(from: id) {
            return imdbID
        }
        return try await seriesDetail(for: id, type: type)?.imdbID?.validIMDbID
    }

    private func curatedResult(
        seedItems: [MediaPreview],
        type: MediaType,
        page: Int
    ) async throws -> MetadataSearchResult {
        guard page <= 1 else {
            return MetadataSearchResult(items: [], page: page, totalPages: 1, totalResults: seedItems.count)
        }

        let hydrationCount = OMDbCuratedHydrationPolicy.prefixCount(for: seedItems.count)
        guard hydrationCount > 0 else {
            return MetadataSearchResult(items: [], page: 1, totalPages: 1, totalResults: 0)
        }

        let hydrationCandidates = Array(seedItems.prefix(hydrationCount))
        var indexed: [(Int, MediaPreview)] = []
        var firstError: Error?
        indexed.reserveCapacity(hydrationCandidates.count)

        let hydrationResults = await withTaskGroup(of: (Int, Result<MediaPreview, Error>).self) { group in
            for (index, candidate) in hydrationCandidates.enumerated() {
                group.addTask { [self] in
                    do {
                        return (
                            index,
                            .success(try await getDetail(id: candidate.id, type: type).mediaPreview)
                        )
                    } catch {
                        return (index, .failure(error))
                    }
                }
            }

            var results: [(Int, Result<MediaPreview, Error>)] = []
            results.reserveCapacity(hydrationCandidates.count)
            for await result in group { results.append(result) }
            return results
        }

        for (index, result) in hydrationResults {
            switch result {
            case .success(let preview):
                indexed.append((index, preview))
            case .failure(let error):
                if firstError == nil { firstError = error }
            }
        }

        if Task.isCancelled { throw CancellationError() }
        if indexed.isEmpty, let firstError { throw firstError }

        var items = seedItems
        for (index, preview) in indexed where items.indices.contains(index) {
            // getDetail validates the requested IMDb id and media type before
            // returning, so replacing by position cannot graft another title.
            // OMDb remains authoritative for metadata/rating; the versioned
            // snapshot retains only missing artwork. This also prevents a dual
            // configuration from launching a second TMDb request wave merely
            // to recover the backdrop that was already on first paint.
            var hydrated = preview
            hydrated.posterPath = hydrated.posterPath ?? items[index].posterPath
            hydrated.backdropPath = hydrated.backdropPath ?? items[index].backdropPath
            items[index] = hydrated
        }
        return MetadataSearchResult(items: items, page: 1, totalPages: 1, totalResults: items.count)
    }

    private func enrichedSearchPreviews(
        from previews: [MediaPreview],
        fallbackType: MediaType?
    ) async throws -> [MediaPreview] {
        guard !previews.isEmpty else { return [] }

        let boundedPreviews = Array(previews.prefix(OMDbResponseLimits.enrichedSearchItems))
        let maxConcurrentEnrichments = 4
        var indexed: [(Int, MediaPreview)] = []
        indexed.reserveCapacity(boundedPreviews.count)
        var startIndex = boundedPreviews.startIndex

        while startIndex < boundedPreviews.endIndex {
            let endIndex = min(startIndex + maxConcurrentEnrichments, boundedPreviews.endIndex)
            let batchResults = try await withThrowingTaskGroup(of: (Int, MediaPreview).self) { group in
                for index in startIndex..<endIndex {
                    let preview = boundedPreviews[index]
                    group.addTask { [self] in
                        let enriched = try await enrichedSearchPreview(preview, fallbackType: fallbackType)
                        return (index, enriched)
                    }
                }

                var results: [(Int, MediaPreview)] = []
                results.reserveCapacity(endIndex - startIndex)
                for try await item in group {
                    results.append(item)
                }
                return results
            }
            indexed.append(contentsOf: batchResults)
            startIndex = endIndex
        }

        return indexed.sorted { $0.0 < $1.0 }.map(\.1)
    }

    private func enrichedSearchPreview(
        _ preview: MediaPreview,
        fallbackType: MediaType?
    ) async throws -> MediaPreview {
        do {
            guard let imdbID = Self.imdbID(from: preview.id) else { return preview }
            // Use the canonical title request shape so a later Detail open can
            // reuse this response rather than paying another per-ID fetch.
            let response: OMDbTitleResponse = try await request(params: ["i": imdbID, "plot": "full"])
            try Task.checkCancellation()
            guard response.normalizedIMDbID == imdbID,
                  MediaType(omdbType: response.type) == (fallbackType ?? preview.type) else {
                return preview
            }
            var enriched = response.mediaItem(
                fallbackType: fallbackType ?? preview.type
            ).mediaPreview
            if enriched.posterPath == nil {
                enriched.posterPath = preview.posterPath
            }
            if enriched.backdropPath == nil {
                enriched.backdropPath = preview.backdropPath
            }
            return enriched
        } catch is CancellationError {
            throw CancellationError()
        } catch OMDbError.notFound {
            // A title can disappear between the search and detail calls. That
            // title is honestly unrated, unlike a transport/auth/quota failure
            // which means the requested rating operation did not complete.
            return preview
        } catch {
            throw error
        }
    }

    /// Session-scoped response memo + in-flight coalescing. OMDb has no batch endpoint
    /// and free keys are rate-limited, so identical lookups (e.g. the Popular row reusing
    /// Trending ids, pull-to-refresh, getSeasons re-reading a just-fetched detail) must not
    /// pay a second network round trip. Only successful, validated payloads are cached;
    /// errors and "Response": "False" bodies are never cached, so retries stay live.
    private static let responseCacheTTL: TimeInterval = 10 * 60
    private static let responseCacheEntryLimit = 256
    private var cachedResponsesByRequestKey: [String: (data: Data, fetchedAt: Date)] = [:]

    /// Whether this key was refused by OMDb earlier in this app session (the
    /// app's own OMDb session; Settings reads it for its warning).
    static func isKeyRejectedThisSession(apiKey: String) -> Bool {
        OMDbKeyRejections.shared.contains(credentialFingerprint(apiKey), on: defaultSession)
    }

    private func request<T: Decodable & OMDbResponseChecking>(params: [String: String],
                                                               refreshCachedValue: Bool = false,
                                                               maximumAge: TimeInterval? = nil) async throws -> T {
        let fingerprint = Self.credentialFingerprint(apiKey)
        // A key OMDb already refused is not sent again this session.
        guard !OMDbKeyRejections.shared.contains(fingerprint, on: session) else { throw OMDbError.unauthorized }
        do {
            return try await unrecordedRequest(params: params, refreshCachedValue: refreshCachedValue, maximumAge: maximumAge)
        } catch OMDbError.unauthorized {
            OMDbKeyRejections.shared.record(fingerprint, on: session)
            throw OMDbError.unauthorized
        }
    }

    private func unrecordedRequest<T: Decodable & OMDbResponseChecking>(params: [String: String],
                                                                         refreshCachedValue: Bool,
                                                                         maximumAge: TimeInterval?) async throws -> T {
        try Task.checkCancellation()
        let cacheKey = Self.requestCacheKey(for: params)

        if usesPersistentSharedCache {
            let scopedCacheKey = "\(Self.credentialFingerprint(apiKey))|\(cacheKey)"
            let requestURL = try requestURL(params: params)
            let projection = OMDbDiskCacheProjection(
                apiKey: apiKey.trimmingCharacters(in: .whitespacesAndNewlines),
                requestURL: requestURL.absoluteString
            )
            let data = try await OMDbSharedResponseStore.shared.data(
                for: scopedCacheKey,
                persistenceProjection: projection,
                refreshCachedValue: refreshCachedValue,
                maximumAge: maximumAge
            ) { [self] in
                try await fetchResponseDataWithRetry(params: params)
            }
            try Task.checkCancellation()
            do {
                return try validatedResponse(from: data, cacheKey: nil)
            } catch {
                await OMDbSharedResponseStore.shared.remove(requestKey: scopedCacheKey)
                throw error
            }
        }

        if !refreshCachedValue, let cached = cachedResponsesByRequestKey[cacheKey],
           Date().timeIntervalSince(cached.fetchedAt) < min(Self.responseCacheTTL, maximumAge ?? Self.responseCacheTTL) {
            try Task.checkCancellation()
            return try validatedResponse(from: cached.data, cacheKey: nil)
        }

        let data = try await localSingleFlight.value(
            for: cacheKey,
            operation: { [self] in
                try await fetchResponseDataWithRetry(params: params)
            },
            didSucceed: { [weak self] data in
                await self?.storeLocalResponse(data, cacheKey: cacheKey)
            }
        )
        try Task.checkCancellation()
        do {
            return try validatedResponse(from: data, cacheKey: nil)
        } catch {
            cachedResponsesByRequestKey[cacheKey] = nil
            throw error
        }
    }

    private func storeLocalResponse(_ data: Data, cacheKey: String) {
        if cachedResponsesByRequestKey.count >= Self.responseCacheEntryLimit {
            cachedResponsesByRequestKey.removeAll(keepingCapacity: true)
        }
        cachedResponsesByRequestKey[cacheKey] = (data, Date())
    }

    private func validatedResponse<T: Decodable & OMDbResponseChecking>(
        from data: Data,
        cacheKey: String?
    ) throws -> T {
        let decoded = try JSONDecoder().decode(T.self, from: data)
        if decoded.isFalseResponse {
            let message = OMDbErrorRedactionPolicy.sanitized(decoded.errorMessage ?? "OMDb request failed.")
            if message.localizedCaseInsensitiveContains("not found") {
                throw OMDbError.notFound
            }
            if message.localizedCaseInsensitiveContains("invalid api key") {
                throw OMDbError.unauthorized
            }
            throw OMDbError.apiError(message)
        }
        if let cacheKey {
            if cachedResponsesByRequestKey.count >= Self.responseCacheEntryLimit {
                cachedResponsesByRequestKey.removeAll(keepingCapacity: true)
            }
            cachedResponsesByRequestKey[cacheKey] = (data, Date())
        }
        return decoded
    }

    private func fetchResponseDataWithRetry(params: [String: String]) async throws -> Data {
        let maximumAttempts = 3
        var attempt = 0
        while true {
            try Task.checkCancellation()
            attempt += 1
            do {
                return try await requestGate.withPermit { [self] in
                    try await fetchResponseData(params: params)
                }
            } catch {
                guard attempt < maximumAttempts, Self.isRetryable(error) else {
                    throw Self.publicError(from: error)
                }
                // A 429 has already installed a process-wide server-directed
                // cooldown on the request gate. Do not add an independent row-
                // local retry timer that lets other rows race ahead of it.
                if !(error is OMDbRateLimitedResponse) {
                    try await Task.sleep(for: .milliseconds(250 * attempt))
                }
            }
        }
    }

    private static func isRetryable(_ error: Error) -> Bool {
        if error is CancellationError { return false }
        if error is OMDbRateLimitedResponse { return true }
        if let urlError = error as? URLError {
            switch urlError.code {
            case .timedOut, .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed,
                 .networkConnectionLost, .notConnectedToInternet, .resourceUnavailable:
                return true
            default:
                return false
            }
        }
        if case OMDbError.httpError(let status, _) = error {
            return status == 408 || status == 429 || (500...599).contains(status)
        }
        return false
    }

    private static func publicError(from error: Error) -> Error {
        guard let rateLimited = error as? OMDbRateLimitedResponse else { return error }
        return OMDbError.httpError(rateLimited.statusCode, rateLimited.sanitizedBody)
    }

    private func fetchResponseData(params: [String: String]) async throws -> Data {
        let url = try requestURL(params: params)
        var request = URLRequest(url: url)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.httpShouldHandleCookies = false
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("no-store", forHTTPHeaderField: "Cache-Control")
        request.setValue("no-cache", forHTTPHeaderField: "Pragma")

        let (data, response) = try await BoundedHTTPResponseLoader.data(
            for: request,
            session: session,
            redirectPolicy: .sameOrigin,
            isolatesSensitiveRequest: true,
            maximumBytes: HTTPResponseBudget.metadataProvider
        )
        guard let http = response as? HTTPURLResponse else { throw OMDbError.invalidResponse }
        if http.statusCode == 429 {
            let cooldown = OMDbRetryAfterPolicy.cooldown(
                from: http.value(forHTTPHeaderField: "Retry-After")
            )
            await requestGate.registerCooldown(cooldown)
            throw OMDbRateLimitedResponse(
                statusCode: http.statusCode,
                sanitizedBody: OMDbErrorRedactionPolicy.sanitized(
                    String(data: data, encoding: .utf8) ?? ""
                )
            )
        }
        guard (200...299).contains(http.statusCode) else {
            throw OMDbError.httpError(
                http.statusCode,
                OMDbErrorRedactionPolicy.sanitized(String(data: data, encoding: .utf8) ?? "")
            )
        }
        try Self.validateTransportPayload(data)
        return data
    }

    private func requestURL(params: [String: String]) throws -> URL {
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty else { throw OMDbError.unauthorized }
        guard var components = URLComponents(string: baseURL) else { throw OMDbError.invalidURL }

        var queryItems = params.keys.sorted().map {
            URLQueryItem(name: $0, value: params[$0])
        }
        queryItems.append(URLQueryItem(name: "apikey", value: trimmedKey))
        components.queryItems = queryItems

        guard let url = components.url else { throw OMDbError.invalidURL }
        return url
    }

    /// Prevent false OMDb responses (invalid keys, quota errors, not-found
    /// payloads) from entering the relaunch cache. Typed decoding still runs in
    /// `validatedResponse` so endpoint-specific models remain strict.
    private static func validateTransportPayload(_ data: Data) throws {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let response = object["Response"] as? String,
              response.localizedCaseInsensitiveCompare("False") == .orderedSame else {
            return
        }
        let message = OMDbErrorRedactionPolicy.sanitized(object["Error"] as? String ?? "OMDb request failed.")
        if message.localizedCaseInsensitiveContains("not found") {
            throw OMDbError.notFound
        }
        if message.localizedCaseInsensitiveContains("invalid api key") {
            throw OMDbError.unauthorized
        }
        throw OMDbError.apiError(message)
    }

    private static func requestCacheKey(for params: [String: String]) -> String {
        OMDbRequestIdentityPolicy.cacheKey(for: params)
    }

    private static func credentialFingerprint(_ apiKey: String) -> String {
        let normalized = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        return SHA256.hash(data: Data(normalized.utf8))
            .prefix(16)
            .map { String(format: "%02x", $0) }
            .joined()
    }

    private static func imdbID(from id: String) -> String? {
        IMDbIdentifierPolicy.bareIDForOMDbRequest(from: id)
    }

    private static func omdbMediaID(imdbID: String, type: MediaType) -> String {
        IMDbIdentifierPolicy.canonicalMediaID(imdbID: imdbID, type: type)
            ?? "\(type.rawValue)-omdb-\(normalizedIMDbID(imdbID))"
    }

    private static func omdbEpisodeID(imdbID: String) -> String {
        IMDbIdentifierPolicy.canonicalEpisodeID(imdbID: imdbID)
            ?? "episode-omdb-\(normalizedIMDbID(imdbID))"
    }

    private static func omdbSeasonEpisodeID(seriesIMDbID: String, season: Int, episode: Int) -> String {
        "\(omdbMediaID(imdbID: seriesIMDbID, type: .series))-\(String(format: "s%02de%02d", season, episode))"
    }

    private static func normalizedIMDbID(_ imdbID: String) -> String {
        IMDbIdentifierPolicy.normalizedID(from: imdbID) ?? imdbID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
}

enum OMDbTitleLookupPolicy {
    static func lookupID(title rawTitle: String, year: Int?) -> String {
        let title = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return title }
        guard let year, (1000...9999).contains(year) else { return title }
        if titleLookup(from: title)?.year != nil {
            return title
        }
        return "\(title) (\(year))"
    }

    static func titleLookup(from id: String) -> (title: String, year: Int?)? {
        let trimmedID = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedID.isEmpty else { return nil }

        if trimmedID.hasSuffix(")"),
           let openRange = trimmedID.range(of: " (", options: .backwards) {
            let yearStart = openRange.upperBound
            let yearEnd = trimmedID.index(before: trimmedID.endIndex)
            let yearString = String(trimmedID[yearStart..<yearEnd])
            let title = String(trimmedID[..<openRange.lowerBound])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if yearString.count == 4, let year = Int(yearString), !title.isEmpty {
                return (title, year)
            }
        }

        return (trimmedID, nil)
    }
}

private protocol OMDbResponseChecking {
    var response: String? { get }
    var errorMessage: String? { get }
}

private extension OMDbResponseChecking {
    var isFalseResponse: Bool { response?.localizedCaseInsensitiveCompare("False") == .orderedSame }
}

private enum OMDbErrorRedactionPolicy {
    private static let urlPattern = SensitiveURLQueryPolicy.regularExpression(
        pattern: #"(https?):\/\/[^\s"']+"#,
        options: [.caseInsensitive]
    )

    private static let sensitiveAssignmentPattern = SensitiveURLQueryPolicy.regularExpression(
        pattern: #"(?i)(?<![A-Za-z0-9_-])(?:"# + SensitiveURLQueryPolicy.assignmentNameAlternationPattern + #")=([^\s&]+)"#,
        options: []
    )

    static func sanitized(_ message: String) -> String {
        let urlRedacted = redactURLs(in: message)
        let assignmentRedacted = redactSensitiveAssignments(in: urlRedacted)
        return SensitiveURLQueryPolicy.redactedBearerTokens(in: assignmentRedacted)
    }

    private static func redactURLs(in message: String) -> String {
        guard let urlPattern else { return message }
        let nsRange = NSRange(message.startIndex..<message.endIndex, in: message)
        let matches = urlPattern.matches(in: message, options: [], range: nsRange)
        guard !matches.isEmpty else { return message }

        var redacted = message
        for match in matches.reversed() {
            guard let range = Range(match.range, in: redacted) else { continue }
            let candidate = String(redacted[range])
            redacted.replaceSubrange(range, with: redactedURLString(candidate))
        }
        return redacted
    }

    private static func redactedURLString(_ value: String) -> String {
        guard var components = URLComponents(string: value) else { return "<redacted-url>" }
        if components.user?.isEmpty == false {
            components.user = "REDACTED"
        }
        if components.password?.isEmpty == false {
            components.password = "REDACTED"
        }
        components.queryItems = components.queryItems?.map { item in
            URLQueryItem(
                name: item.name,
                value: SensitiveURLQueryPolicy.isSensitiveName(item.name) ? "REDACTED" : item.value
            )
        }
        components.fragment = nil
        return components.string ?? "<redacted-url>"
    }

    private static func redactSensitiveAssignments(in message: String) -> String {
        guard let sensitiveAssignmentPattern else { return message }
        let nsRange = NSRange(message.startIndex..<message.endIndex, in: message)
        let matches = sensitiveAssignmentPattern.matches(in: message, options: [], range: nsRange)
        guard !matches.isEmpty else { return message }

        var redacted = message
        for match in matches.reversed() {
            guard match.numberOfRanges > 1,
                  let valueRange = Range(match.range(at: 1), in: redacted) else {
                continue
            }
            redacted.replaceSubrange(valueRange, with: "REDACTED")
        }
        return redacted
    }
}

private enum OMDbArtworkURLPolicy {
    private static let highQualityAmazonTransform = "QL90_UX600_"
    private static let allowedExactHosts: Set<String> = [
        "img.omdbapi.com",
        "ia.media-imdb.com",
        "images-eu.ssl-images-amazon.com",
        "images-fe.ssl-images-amazon.com",
        "images-na.ssl-images-amazon.com",
        "m.media-amazon.com",
    ]

    static func isAllowed(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(),
              scheme == "https",
              url.port == nil || url.port == 443,
              let host = url.host?.lowercased(),
              !host.isEmpty,
              url.user == nil,
              url.password == nil,
              !SensitiveURLQueryPolicy.containsSensitiveQueryItem(in: url),
              !SensitiveURLQueryPolicy.containsSensitiveFragment(in: url) else {
            return false
        }
        return allowedExactHosts.contains(host)
    }

    static func displayURLString(for url: URL) -> String {
        guard let host = url.host?.lowercased(),
              shouldUpgradeAmazonArtwork(host: host),
              var components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let upgradedPath = upgradedAmazonArtworkPath(components.percentEncodedPath) else {
            return url.absoluteString
        }

        components.percentEncodedPath = upgradedPath
        return components.url?.absoluteString ?? url.absoluteString
    }

    private static func shouldUpgradeAmazonArtwork(host: String) -> Bool {
        host == "m.media-amazon.com"
            || host == "images-eu.ssl-images-amazon.com"
            || host == "images-fe.ssl-images-amazon.com"
            || host == "images-na.ssl-images-amazon.com"
            || host == "ia.media-imdb.com"
    }

    private static func upgradedAmazonArtworkPath(_ path: String) -> String? {
        guard let transformStart = path.range(of: "_V1_")?.upperBound,
              let extensionRange = path.range(
                  of: #"\.(jpg|jpeg|png|webp)$"#,
                  options: [.regularExpression, .caseInsensitive]
              ) else {
            return nil
        }

        return "\(path[..<transformStart])\(highQualityAmazonTransform)\(path[extensionRange.lowerBound...])"
    }
}

private struct OMDbSearchResponse: Decodable, OMDbResponseChecking {
    let search: [OMDbSearchItem]
    let totalResults: String?
    let response: String?
    let errorMessage: String?

    enum CodingKeys: String, CodingKey {
        case search = "Search"
        case totalResults
        case response = "Response"
        case errorMessage = "Error"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        search = Array((try container.decodeIfPresent([OMDbSearchItem].self, forKey: .search) ?? [])
            .prefix(OMDbResponseLimits.searchItems))
        totalResults = try container.decodeIfPresent(String.self, forKey: .totalResults)
        response = try container.decodeIfPresent(String.self, forKey: .response)
        errorMessage = try container.decodeIfPresent(String.self, forKey: .errorMessage)
    }
}

private struct OMDbSearchItem: Decodable {
    let title: String
    let year: String?
    let imdbID: String
    let type: String?
    let poster: String?

    enum CodingKeys: String, CodingKey {
        case title = "Title"
        case year = "Year"
        case imdbID
        case type = "Type"
        case poster = "Poster"
    }

    var mediaPreview: MediaPreview? {
        guard let mediaType = MediaType(omdbType: type), let stableID = imdbID.validIMDbID else { return nil }
        return MediaPreview(
            id: IMDbIdentifierPolicy.canonicalMediaID(imdbID: stableID, type: mediaType)
                ?? "\(mediaType.rawValue)-omdb-\(stableID)",
            type: mediaType,
            title: title.nilIfPlaceholder ?? "Unknown",
            year: year.omdbYear,
            posterPath: poster.validOMDbArtworkPath,
            backdropPath: nil,
            imdbRating: nil,
            tmdbId: nil
        )
    }
}

private struct OMDbTitleResponse: Decodable, OMDbResponseChecking {
    let title: String?
    let year: String?
    let rated: String?
    let released: String?
    let runtime: String?
    let genre: String?
    let plot: String?
    let poster: String?
    let imdbRating: String?
    let imdbID: String?
    let type: String?
    let totalSeasons: String?
    let response: String?
    let errorMessage: String?
    /// Lenient: a malformed score must not fail the title it belongs to.
    let ratings: OMDbLenientRatings?
    let metascore: OMDbLenientText?

    enum CodingKeys: String, CodingKey {
        case title = "Title"
        case year = "Year"
        case rated = "Rated"
        case released = "Released"
        case runtime = "Runtime"
        case genre = "Genre"
        case plot = "Plot"
        case poster = "Poster"
        case imdbRating
        case imdbID
        case type = "Type"
        case totalSeasons
        case response = "Response"
        case errorMessage = "Error"
        case ratings = "Ratings"
        case metascore = "Metascore"
    }

    var externalRatings: TitleExternalRatings {
        TitleExternalRatings.fromOMDb(imdbRating: imdbRating,
                                      ratings: ratings?.entries ?? [],
                                      metascore: metascore?.value)
    }

    func mediaItem(fallbackType: MediaType) -> MediaItem {
        let mediaType = MediaType(omdbType: type) ?? fallbackType
        let normalizedTitle = title.nilIfPlaceholder
        let displayTitle = normalizedTitle ?? "Unknown"
        let parsedYear = year.omdbYear
        let stableID: String
        if let imdbID = imdbID?.validIMDbID {
            stableID = IMDbIdentifierPolicy.canonicalMediaID(imdbID: imdbID, type: mediaType)
                ?? "\(mediaType.rawValue)-omdb-\(imdbID)"
        } else if let normalizedTitle {
            stableID = parsedYear.map { "\(normalizedTitle) (\($0))" } ?? normalizedTitle
        } else {
            stableID = parsedYear.map { "Unknown (\($0))" } ?? "Unknown"
        }
        return MediaItem(
            id: stableID,
            type: mediaType,
            title: displayTitle,
            year: parsedYear,
            posterPath: poster.validOMDbArtworkPath,
            backdropPath: nil,
            overview: plot.nilIfPlaceholder,
            genres: genre.omdbGenres,
            imdbRating: MediaRatingPolicy.normalizedOMDbIMDbRating(imdbRating),
            runtime: runtime.omdbRuntimeMinutes,
            status: rated.nilIfPlaceholder,
            tmdbId: nil,
            lastFetched: Date()
        )
    }

    var normalizedIMDbID: String? {
        imdbID?.validIMDbID
    }

}

/// OMDb's `Ratings` array. Entries without string `Source` and `Value` are
/// skipped, and a non-array value reads as no ratings.
private struct OMDbLenientRatings: Decodable {
    let entries: [(source: String, value: String)]

    private struct Entry: Decodable {
        let source: String?
        let value: String?
        enum CodingKeys: String, CodingKey { case source = "Source", value = "Value" }
        init(from decoder: Decoder) throws {
            let container = try? decoder.container(keyedBy: CodingKeys.self)
            source = try? container?.decodeIfPresent(String.self, forKey: .source)
            value = try? container?.decodeIfPresent(String.self, forKey: .value)
        }
    }

    init(from decoder: Decoder) throws {
        let rows = (try? decoder.singleValueContainer().decode([Entry].self)) ?? []
        entries = rows.prefix(16).compactMap { row in
            guard let source = row.source, let value = row.value else { return nil }
            return (source: source, value: value)
        }
    }
}

/// A string field that OMDb might send as a number; anything else is nil.
private struct OMDbLenientText: Decodable {
    let value: String?

    init(from decoder: Decoder) throws {
        let container = try? decoder.singleValueContainer()
        if let text = try? container?.decode(String.self) {
            value = text
        } else if let number = try? container?.decode(Int.self) {
            value = String(number)
        } else {
            value = nil
        }
    }
}

private struct OMDbSeasonResponse: Decodable, OMDbResponseChecking {
    let title: String?
    let season: String?
    let episodes: [OMDbEpisodeItem]
    let truncated: Bool
    let response: String?
    let errorMessage: String?

    enum CodingKeys: String, CodingKey {
        case title = "Title"
        case season = "Season"
        case episodes = "Episodes"
        case response = "Response"
        case errorMessage = "Error"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        title = try container.decodeIfPresent(String.self, forKey: .title)
        season = try container.decodeIfPresent(String.self, forKey: .season)
        let rows = try container.decodeIfPresent([OMDbEpisodeItem].self, forKey: .episodes) ?? []
        truncated = rows.count > OMDbResponseLimits.seasonEpisodes
        episodes = Array(rows.prefix(OMDbResponseLimits.seasonEpisodes))
        response = try container.decodeIfPresent(String.self, forKey: .response)
        errorMessage = try container.decodeIfPresent(String.self, forKey: .errorMessage)
    }
}

private struct OMDbEpisodeItem: Decodable {
    let title: String?
    let released: String?
    let episode: String?
    let imdbRating: String?
    let imdbID: String?

    enum CodingKeys: String, CodingKey {
        case title = "Title"
        case released = "Released"
        case episode = "Episode"
        case imdbRating
        case imdbID
    }
}

enum OMDbError: LocalizedError, Equatable, Sendable {
    case invalidURL
    case invalidResponse
    case unauthorized
    case notFound
    case unsupported(String)
    case apiError(String)
    case httpError(Int, String)

    var errorDescription: String? {
        switch self {
        case .invalidURL:
            return "Invalid OMDb URL."
        case .invalidResponse:
            return "Invalid OMDb response."
        case .unauthorized:
            return "Invalid OMDb API key."
        case .notFound:
            return "OMDb title not found."
        case .unsupported(let message):
            return message
        case .apiError(let message):
            return message
        case .httpError(let status, let message):
            return "OMDb HTTP \(status): \(message)"
        }
    }
}

private enum OMDbDiscoveryCatalog {
    static func trendingPreviews(for type: MediaType) -> [MediaPreview] {
        let snapshot = BundledDiscoverSnapshot.current
        switch type {
        case .movie:
            return snapshot.trendingMovies
        case .series:
            return snapshot.trendingShows
        }
    }

    static func previews(for category: MediaCategory, type: MediaType) -> [MediaPreview] {
        let snapshot = BundledDiscoverSnapshot.current
        switch (category, type) {
        case (.popular, .movie):
            return snapshot.popularMovies
        case (.topRated, .movie):
            return snapshot.topRatedMovies
        case (.topRated, .series):
            return snapshot.trendingShows.sorted { ($0.imdbRating ?? 0) > ($1.imdbRating ?? 0) }
        case (.nowPlaying, .movie), (.upcoming, .movie):
            return snapshot.nowPlayingMovies
        case (.airingToday, .series), (.onTheAir, .series):
            return snapshot.trendingShows
        default:
            return trendingPreviews(for: type)
        }
    }

    static func query(for genreId: Int?, type: MediaType) -> String {
        guard let genreId else { return type == .movie ? "movie" : "series" }
        switch genreId {
        case 28, 10759: return "action"
        case 12: return "adventure"
        case 16: return "animated"
        case 35: return "comedy"
        case 80: return "crime"
        case 99: return "documentary"
        case 18: return "drama"
        case 14, 10765: return "fantasy"
        case 27: return "horror"
        case 9648: return "mystery"
        case 10749: return "romance"
        case 878: return "sci-fi"
        case 53: return "thriller"
        default: return type == .movie ? "movie" : "series"
        }
    }

    static func genres(for type: MediaType) -> [Genre] {
        switch type {
        case .movie:
            return [
                Genre(id: 28, name: "Action"), Genre(id: 12, name: "Adventure"),
                Genre(id: 16, name: "Animation"), Genre(id: 35, name: "Comedy"),
                Genre(id: 80, name: "Crime"), Genre(id: 99, name: "Documentary"),
                Genre(id: 18, name: "Drama"), Genre(id: 14, name: "Fantasy"),
                Genre(id: 27, name: "Horror"), Genre(id: 9648, name: "Mystery"),
                Genre(id: 10749, name: "Romance"), Genre(id: 878, name: "Science Fiction"),
                Genre(id: 53, name: "Thriller"),
            ]
        case .series:
            return [
                Genre(id: 10759, name: "Action & Adventure"), Genre(id: 16, name: "Animation"),
                Genre(id: 35, name: "Comedy"), Genre(id: 80, name: "Crime"),
                Genre(id: 99, name: "Documentary"), Genre(id: 18, name: "Drama"),
                Genre(id: 10765, name: "Sci-Fi & Fantasy"), Genre(id: 9648, name: "Mystery"),
            ]
        }
    }
}

private extension MediaItem {
    var mediaPreview: MediaPreview {
        MediaPreview(
            id: id,
            type: type,
            title: title,
            year: year,
            posterPath: posterPath,
            backdropPath: backdropPath,
            imdbRating: imdbRating,
            tmdbId: tmdbId
        )
    }
}

private extension MediaType {
    var omdbType: String {
        switch self {
        case .movie: return "movie"
        case .series: return "series"
        }
    }

    init?(omdbType: String?) {
        switch omdbType?.lowercased() {
        case "movie": self = .movie
        case "series": self = .series
        default: return nil
        }
    }
}

private extension Optional where Wrapped == String {
    var validIMDbID: String? {
        guard let value = self else { return nil }
        return value.validIMDbID
    }

    var validOMDbArtworkPath: String? {
        guard let value = self else { return nil }
        return value.validOMDbArtworkPath
    }

    var nilIfPlaceholder: String? {
        guard let value = self else { return nil }
        return value.nilIfPlaceholder
    }

    var omdbYear: Int? {
        guard let value = self else { return nil }
        return value.omdbYear
    }

    var omdbRuntimeMinutes: Int? {
        guard let value = self else { return nil }
        return value.omdbRuntimeMinutes
    }

    var omdbGenres: [String] {
        guard let value = self else { return [] }
        return value.omdbGenres
    }
}

private extension String {
    var validIMDbID: String? {
        IMDbIdentifierPolicy.normalizedID(from: self)
    }

    var validOMDbArtworkPath: String? {
        guard let trimmed = nilIfPlaceholder else { return nil }
        guard let url = URL(string: trimmed),
              OMDbArtworkURLPolicy.isAllowed(url) else {
            return nil
        }
        return OMDbArtworkURLPolicy.displayURLString(for: url)
    }

    var nilIfPlaceholder: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.lowercased() != "n/a" else { return nil }
        return trimmed
    }

    var omdbYear: Int? {
        guard let value = nilIfPlaceholder else { return nil }
        let prefix = value.prefix(4)
        return prefix.count == 4 ? Int(prefix) : nil
    }

    var omdbRuntimeMinutes: Int? {
        guard let value = nilIfPlaceholder,
              let number = value.split(separator: " ").first.flatMap({ Int($0) }),
              (1...OMDbResponseLimits.runtimeMinutes).contains(number) else {
            return nil
        }
        return number
    }

    var omdbGenres: [String] {
        split(separator: ",")
            .compactMap { String($0).nilIfPlaceholder }
    }
}
