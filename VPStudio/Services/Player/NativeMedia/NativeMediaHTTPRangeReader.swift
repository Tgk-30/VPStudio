import Foundation

enum NativeMediaRangeValidator: Equatable, Sendable {
    case entityTag(String)
    case lastModified(String)

    var ifRangeValue: String {
        switch self { case .entityTag(let value), .lastModified(let value): return value }
    }

    fileprivate func provesReplacement(of previous: Self) -> Bool {
        switch (self, previous) {
        case let (.entityTag(current), .entityTag(old)),
             let (.lastModified(current), .lastModified(old)):
            return current != old
        default:
            return false
        }
    }

    static func validated(_ response: HTTPURLResponse) -> Self? {
        if let tag = response.value(forHTTPHeaderField: "ETag") {
            guard tag.utf8.count <= 8_192, tag.utf8.count >= 2, tag.first == "\"", tag.last == "\"",
                  tag.dropFirst().dropLast().utf8.allSatisfy({ $0 == 0x21 || (0x23...0x7E).contains($0) || $0 >= 0x80 }) else { return nil }
            return .entityTag(tag)
        }
        // RFC 9110 §§8.8.2.2/13.1.5 permit a strong date when no ETag exists.
        // Keep a conservative clock margin; recent/undated objects still fail.
        guard let modified = response.value(forHTTPHeaderField: "Last-Modified"),
              let date = response.value(forHTTPHeaderField: "Date"), modified.utf8.count == 29, date.utf8.count == 29 else { return nil }
        let parser = DateFormatter()
        parser.locale = Locale(identifier: "en_US_POSIX")
        parser.calendar = Calendar(identifier: .gregorian)
        parser.timeZone = TimeZone(secondsFromGMT: 0)
        parser.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
        parser.isLenient = false
        guard let changedAt = parser.date(from: modified), let respondedAt = parser.date(from: date),
              parser.string(from: changedAt) == modified, parser.string(from: respondedAt) == date,
              respondedAt.timeIntervalSince(changedAt) >= 60 else { return nil }
        return .lastModified(modified)
    }
}

/// Trace only: what the server did while a film opened. One line for each of an
/// opening's first requests, in numbers and short words, never an address. A
/// silent server otherwise reads like a slow player: the opening's own limit
/// runs out before the last request does.
final class NativeOpeningDelivery: @unchecked Sendable {
    /// `unfinished`: no finished connection, whichever side is to blame. The system gives the same empty figures
    /// for a server that hangs in the security handshake as for one that isn't there.
    enum Connection: Equatable { case unknown, unfinished, reused, made(TimeInterval) }
    struct Course {
        var began = 0.0
        var connection = Connection.unknown
        var answered: Double?
        var status: Int?
        var bytes = 0
    }

    /// Where an opening writes; a test listens here for its own openings.
    @TaskLocal static var log: @Sendable (String) -> Void = { PlaybackTrace.emit($0) }

    /// Later requests belong to a film that plays.
    static let requestsTraced = 6
    private static let count = NSLock()
    nonisolated(unsafe) private static var openings = 0

    private let opening: Int
    private let start: Double
    private let write: @Sendable (String) -> Void
    private let lock = NSLock()
    private var requests = 0

    init(write: @escaping @Sendable (String) -> Void = NativeOpeningDelivery.log) {
        opening = Self.count.withLock { Self.openings += 1; return Self.openings }
        start = ProcessInfo.processInfo.systemUptime
        self.write = write
    }

    func ended(_ course: Course, _ failure: NativeMediaHTTPRangeReader.Failure?) {
        let number = lock.withLock { requests += 1; return requests }
        // A request that was cancelled before it was sent says nothing.
        guard number <= Self.requestsTraced, course.began > 0 else { return }
        write(Self.line(opening: opening, request: number, since: start, course, failure, now: ProcessInfo.processInfo.systemUptime))
    }

    /// Every word stays under 16 characters: the log's cleaner hides longer ones.
    static func line(opening: Int, request: Int, since start: Double, _ course: Course,
                     _ failure: NativeMediaHTTPRangeReader.Failure?, now: Double) -> String {
        let connect = switch course.connection {
        case .unknown: "unknown"
        case .unfinished: "unfinished"
        case .reused: "reused"
        case .made(let seconds): Self.seconds(seconds)
        }
        // An error, a server that ignores ranges and a changed file are told apart by the answer's number.
        let word = end(failure, answered: course.answered != nil)
        let status = word == "unusable" ? course.status.map { " status=\($0)" } ?? "" : ""
        return "delivery opening=\(opening) request=\(request) at=\(seconds(course.began - start)) connect=\(connect) "
            + "answer=\(course.answered.map { seconds($0 - course.began) } ?? "none") bytes=\(course.bytes) "
            + "took=\(seconds(now - course.began)) end=\(word)\(status)"
    }

    private static func end(_ failure: NativeMediaHTTPRangeReader.Failure?, answered: Bool) -> String {
        switch failure {
        case nil: "complete"
        case .timedOut: answered ? "slow" : "silent"
        case .cancelled: "stopped"
        case .linkUnavailable: "refused"
        case .gatewayUnavailable: "busy"
        case .transport: "broken"
        case .truncatedResponse: "cut"
        case .redirected: "redirected"
        default: "unusable"
        }
    }

    private static func seconds(_ value: Double) -> String { String(format: "%.2fs", value) }

    /// The film in the opening line: the colour kind as a short word, since the
    /// system's own names are long enough for the cleaner to hide.
    static func film(transfer: String?, frameRate: Double?, dolbyVision: UInt8?) -> String {
        let colour = switch transfer {
        case nil: "unknown"
        case let name? where name.contains("2084"): "pq"
        case let name? where name.contains("HLG"): "hlg"
        case let name? where name.contains("709"): "sdr"
        default: "other"
        }
        return "transfer=\(colour) film=\(frameRate.map { String(format: "%.3f", $0) } ?? "unknown")/s "
            + "dolby=\(dolbyVision.map(String.init) ?? "none")"
    }
}

/// Seekable, bounded input for native remuxing. Only this reader's owning worker
/// may read/seek; cancellation may arrive from any thread. FFmpeg never receives
/// the remote URL or opens its own network protocols.
final class NativeMediaHTTPRangeReader: NativeMediaReadAheadControlling, @unchecked Sendable {
    /// Shared by independent readers of one playback session. A new
    /// reader must not silently splice a changed CDN object into old playlists.
    final class RepresentationPin: @unchecked Sendable {
        fileprivate let requests = NativeMediaRequestGate()
        private let lock = NSLock()
        private var value: NativeMediaRangeResponse.Representation?
        private var observedShortPrefix = false
        private var blocks: [Int64: Data] = [:]
        private var recency: [Int64] = []
        private var openingBlocks = Set<Int64>()
        private var bytes = 0
        var cachedByteCount: Int { lock.withLock { bytes } }
        var requestSnapshot: NativeMediaRequestGate.Snapshot { requests.snapshot }
        fileprivate var current: NativeMediaRangeResponse.Representation? { lock.withLock { value } }
        fileprivate var allowsBackwardAlignment: Bool { lock.withLock { !observedShortPrefix } }
        fileprivate func accept(_ representation: NativeMediaRangeResponse.Representation, shortened: Bool) throws {
            try lock.withLock {
                guard value == nil || value == representation else { throw Failure.changedRepresentation }
                value = representation
                observedShortPrefix = observedShortPrefix || shortened
            }
        }
        // Each remux interval reopens the demuxer. Keep up to 32 of its
        // opening reads (at most 1 MiB) inside the existing 8 MiB / 128 slots.
        // A metadata reader may have supplied the first block before us.
        private func retainOpeningBlock(at start: Int64, count: Int) {
            guard openingBlocks.count < 32, count <= 32 * 1_024,
                  start >= 0, start <= Int64(1_024 * 1_024 - count) else { return }
            openingBlocks.insert(start)
        }

        fileprivate func cached(containing position: Int64, opening: Bool) -> (start: Int64, data: Data)? {
            lock.withLock {
                guard let key = recency.last(where: { position >= $0 && position - $0 < Int64(blocks[$0]!.count) }),
                      let data = blocks[key] else { return nil }
                if opening { retainOpeningBlock(at: key, count: data.count) }
                recency.removeAll { $0 == key }; recency.append(key)
                return (key, data)
            }
        }
        fileprivate func remember(_ data: Data, at start: Int64, opening: Bool) {
            lock.withLock {
                if let previous = blocks.removeValue(forKey: start) { bytes -= previous.count }
                openingBlocks.remove(start)
                recency.removeAll { $0 == start }
                while bytes + data.count > 8 * 1_024 * 1_024 || recency.count >= 128 {
                    guard let victim = recency.firstIndex(where: { !openingBlocks.contains($0) }) else { return }
                    if let removed = blocks.removeValue(forKey: recency.remove(at: victim)) { bytes -= removed.count }
                }
                blocks[start] = data; recency.append(start); bytes += data.count
                if opening { retainOpeningBlock(at: start, count: data.count) }
            }
        }
        func removeCachedBytes() {
            lock.withLock { blocks.removeAll(); recency.removeAll(); openingBlocks.removeAll(); bytes = 0 }
        }
    }
    enum Failure: Error, Equatable {
        case invalidSource, invalidExecutor, concurrentAccess, invalidSeek
        case invalidResponse, unsupportedRange, invalidRange, missingValidator
        case linkUnavailable
        case changedRepresentation, responseTooLarge, truncatedResponse
        case gatewayUnavailable(retryAfterSeconds: Int64?)
        case blockedDestination, redirected, timedOut, transport, cancelled
    }
    enum MetadataBudgetError: Error { case exceeded }

    private let stream: StreamInfo
    private let session: URLSession
    private let router: NativeMediaRangeRouter
    /// Whose connection this reader uses, and keeps alive; nil: its own.
    private var film: NativeMediaHTTPRangeReader?
    private let chunkBytes: Int
    private let alignsRanges: Bool
    private var readAheadBytes: Int
    private var sequentialReadAhead = false
    private var isOpeningRead: Bool { !alignsRanges && !sequentialReadAhead }
    /// Where the last opening piece ended, and how long it was.
    private var openingRun: (end: Int64, bytes: Int)?
    /// The part of a film whose small pieces the pin keeps for every reopening.
    private static let openingBytes: Int64 = 1_024 * 1_024
    var maximumReadAheadBytes: Int { chunkBytes }
    private let timeout: TimeInterval
    let representationPin: RepresentationPin?
    private let delivery: NativeOpeningDelivery?
    private let workerLock = NSLock()
    private let stateLock = NSLock()
    private let retryWake = DispatchSemaphore(value: 0)
    private var terminalFailure: Failure?
    private var activeRequest: NativeMediaRangeRequest?
    private var cache = Data()
    private var cacheStart: Int64 = 0
    private var position: Int64 = 0
    private var representation: NativeMediaRangeResponse.Representation?
    private var requestPriority: NativeMediaRequestGate.Priority = .demand
    private var requestPriorityProvider: (@Sendable () -> NativeMediaRequestGate.Priority)?
    private var metadataBudget: (remaining: Int, deadline: TimeInterval)?
    /// Nil: every request asks for `readAheadBytes`, as the other readers do.
    private let openingPieceBytes: Int?
    /// Where the last few pieces ended, and how much to ask for when reading
    /// goes on from there. An MP4 may read its picture and its sound from two
    /// places in turn; each keeps its own size.
    private var runs: [(end: Int64, bytes: Int)] = []
    /// What the first piece after the next seek may be, by the last answer.
    private var restartBytes: Int?
    /// Seconds to an answer and to its last byte, for every piece. Only tests
    /// set it, before the first read: a busy machine's own would vary.
    var pieceTimes: (@Sendable () -> (answer: TimeInterval, body: TimeInterval))?
    private var abandoned = false
    /// Seconds of film read and not yet played; nil while that is not known.
    private var filmInHand: (@Sendable () -> TimeInterval?)?
    /// How the last whole piece came: bytes a second, and seconds to the answer.
    private var lastPace: (rate: Double, answer: TimeInterval)?

    /// The largest range one request may ask for (and the reader's cache).
    static let maximumChunkBytes = 8 * 1_024 * 1_024

    init(stream: StreamInfo, chunkBytes: Int = 1_024 * 1_024, initialReadAheadBytes: Int? = nil,
         openingPieceBytes: Int? = nil,
         timeout: TimeInterval = 30, configuration: URLSessionConfiguration = .ephemeral,
         representationPin: RepresentationPin? = nil, delivery: NativeOpeningDelivery? = nil) throws {
        guard !stream.streamURL.isFileURL, PlayerStreamURLPolicy.isPlayable(stream),
              chunkBytes > 0, chunkBytes <= Self.maximumChunkBytes,
              initialReadAheadBytes.map({ $0 > 0 && $0 <= chunkBytes }) ?? true,
              openingPieceBytes.map({ $0 > 0 && $0 <= chunkBytes }) ?? true,
              timeout.isFinite, timeout > 0, timeout <= 30 else { throw Failure.invalidSource }
        self.stream = stream
        self.chunkBytes = chunkBytes
        readAheadBytes = initialReadAheadBytes ?? chunkBytes
        alignsRanges = initialReadAheadBytes == nil || initialReadAheadBytes == chunkBytes
        self.openingPieceBytes = openingPieceBytes == chunkBytes ? nil : openingPieceBytes
        self.timeout = timeout
        self.representationPin = representationPin
        self.delivery = delivery
        representation = representationPin?.current
        let copy = configuration.copy() as? URLSessionConfiguration ?? configuration
        copy.urlCache = nil
        copy.urlCredentialStorage = nil
        copy.httpCookieStorage = nil
        copy.httpShouldSetCookies = false
        copy.waitsForConnectivity = false
        copy.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        copy.timeoutIntervalForRequest = timeout
        copy.timeoutIntervalForResource = timeout
        let router = NativeMediaRangeRouter()
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        queue.qualityOfService = .userInitiated
        self.router = router
        _ = copy.gated(.streaming)
        session = URLSession(configuration: copy, delegate: router, delegateQueue: queue)
    }

    /// A second cursor in the same film, over the same connection where the server keeps it open: a provider may
    /// allow one. It needs a pin, whose gate lets one request run at a time and this one's wait.
    init(beside film: NativeMediaHTTPRangeReader, chunkBytes: Int, openingPieceBytes: Int) throws {
        guard let pin = film.representationPin, (1...Self.maximumChunkBytes).contains(chunkBytes),
              (1...chunkBytes).contains(openingPieceBytes) else { throw Failure.invalidSource }
        stream = film.stream; session = film.session; router = film.router; timeout = film.timeout
        self.chunkBytes = chunkBytes
        readAheadBytes = chunkBytes
        alignsRanges = true
        self.openingPieceBytes = openingPieceBytes == chunkBytes ? nil : openingPieceBytes
        representationPin = pin
        delivery = nil
        representation = pin.current
        requestPriority = .lookahead
        self.film = film
    }

    deinit { if film == nil { session.invalidateAndCancel() } }

    /// AVPlayer sometimes hides the HTTP status of a refused progressive URL.
    /// Verify that case with one isolated, no-redirect, one-byte request. Do
    /// not wait for a body, retry a gateway response, or start a demuxer.
    static func confirmsLinkRefusal(_ stream: StreamInfo) async -> Bool {
        guard !Task.isCancelled,
              let reader = try? Self(stream: stream, chunkBytes: 1, timeout: 2) else { return false }
        return await withTaskCancellationHandler {
            await Task.detached(priority: .userInitiated) {
                do {
                    let deadline = ProcessInfo.processInfo.systemUptime + 2
                    _ = try reader.requestRange(start: 0, end: 0, deadline: deadline)
                    return false
                } catch {
                    return (error as? Failure) == .linkUnavailable
                }
            }.value
        } onCancel: {
            reader.cancel()
        }
    }

    func cancel() {
        stateLock.lock()
        terminalFailure = .cancelled
        let request = activeRequest
        stateLock.unlock()
        retryWake.signal()
        request?.cancel()
    }

    /// The viewer went elsewhere: what is on its way now is no longer wanted.
    /// Any thread. The read under way returns what has arrived of its piece
    /// (it was validated like any other) instead of an error, so the demuxer
    /// stays whole and the reader usable; the next request starts small.
    /// Does nothing for a reader that always asks for full pieces.
    func abandonReadAhead() {
        guard openingPieceBytes != nil else { return }
        let request = stateLock.withLock { abandoned = true; return activeRequest }
        request?.settleForWhatArrived()
    }

    /// Returns zero only at the confirmed end of the same representation.
    func read(into buffer: UnsafeMutablePointer<UInt8>, count: Int) throws -> Int {
        try onWorker {
            guard count > 0 else { throw Failure.invalidSeek }
            if let representation, position == representation.length { return 0 }
            if cache.isEmpty || position < cacheStart || position - cacheStart >= Int64(cache.count) {
                try refill(at: position, requestedBytes: count)
            }
            if let representation, position == representation.length { return 0 }
            let offset = Int(position - cacheStart)
            let amount = min(count, cache.count - offset)
            guard amount > 0 else { throw Failure.truncatedResponse }
            cache.withUnsafeBytes { bytes in
                buffer.update(from: bytes.baseAddress!.assumingMemoryBound(to: UInt8.self).advanced(by: offset), count: amount)
            }
            position += Int64(amount)
            return amount
        }
    }

    func seek(to offset: Int64, relativeTo origin: Int32) throws -> Int64 {
        try onWorker {
            let base: Int64
            switch origin {
            case SEEK_SET: base = 0
            case SEEK_CUR: base = position
            case SEEK_END:
                try ensureRepresentation()
                base = representation!.length
            default: throw Failure.invalidSeek
            }
            let (target, overflow) = base.addingReportingOverflow(offset)
            guard !overflow, target >= 0, representation.map({ target <= $0.length }) ?? true else {
                throw Failure.invalidSeek
            }
            position = target
            return target
        }
    }

    func size() throws -> Int64 {
        try onWorker {
            try ensureRepresentation()
            return representation!.length
        }
    }

    func setReadAhead(bytes: Int) throws {
        try onWorker {
            guard bytes > 0, bytes <= chunkBytes else { throw Failure.invalidSeek }
            readAheadBytes = bytes
            sequentialReadAhead = true
        }
    }

    func setRequestPriority(_ priority: NativeMediaRequestGate.Priority) throws {
        try onWorker { requestPriority = priority; requestPriorityProvider = nil }
    }

    func setRequestPriorityProvider(_ provider: @escaping @Sendable () -> NativeMediaRequestGate.Priority) throws {
        try onWorker { requestPriorityProvider = provider }
    }

    /// Pieces are then kept to what comes before the film runs out.
    func setFilmInHand(_ seconds: @escaping @Sendable () -> TimeInterval?) throws {
        try onWorker { filmInHand = seconds }
    }

    /// Only the owning metadata worker may borrow this cursor. Charge actual
    /// requests (including retries), not structure reads satisfied from cache.
    func withMetadataRequestBudget<T>(_ count: Int, seconds: TimeInterval, _ operation: () throws -> T) throws -> T {
        guard !Thread.isMainThread, chunkBytes <= 32 * 1_024, representationPin != nil,
              metadataBudget == nil, count > 0, seconds.isFinite, seconds > 0 else { throw Failure.invalidExecutor }
        let deadline = ProcessInfo.processInfo.systemUptime + seconds
        metadataBudget = (count, deadline)
        defer { metadataBudget = nil }
        return try operation()
    }

    private func onWorker<T>(_ operation: () throws -> T) throws -> T {
        guard !Thread.isMainThread else { throw Failure.invalidExecutor }
        guard workerLock.try() else { throw Failure.concurrentAccess }
        defer { workerLock.unlock() }
        try checkTerminal()
        do {
            let result = try operation()
            try checkTerminal()
            return result
        } catch let error as Failure {
            if error != .invalidSeek {
                stateLock.lock()
                terminalFailure = terminalFailure ?? error
                let failure = terminalFailure!
                stateLock.unlock()
                throw failure
            }
            throw error
        }
    }

    private func checkTerminal() throws {
        stateLock.lock()
        let error = terminalFailure
        stateLock.unlock()
        if let error { throw error }
    }

    private func ensureRepresentation() throws {
        if representation == nil { try refill(at: 0) }
    }

    private func refill(at offset: Int64, requestedBytes: Int = 1) throws {
        let began = ProcessInfo.processInfo.systemUptime
        // Recheck the approved destination for every network request. Redirects
        // are deliberately rejected; resolve the provider capability beforehand.
        guard PlayerStreamURLPolicy.permitsResolvedDestination(stream) else { throw Failure.blockedDestination }
        if let cached = representationPin?.cached(containing: offset, opening: isOpeningRead) {
            representation = representationPin?.current ?? representation
            cacheStart = cached.start; cache = cached.data
            return
        }
        let limit = min(timeout, metadataBudget.map { $0.deadline - began } ?? timeout)
        guard limit > 0 else { throw MetadataBudgetError.exceeded }
        if let pin = representationPin {
            do {
                let fallback = requestPriority
                try pin.requests.withPermit(priorityProvider: requestPriorityProvider ?? { fallback }, timeout: limit, checkCancellation: checkTerminal) {
                    // Another reader may have filled this block while we waited.
                    if let cached = pin.cached(containing: offset, opening: isOpeningRead) {
                        representation = pin.current ?? representation
                        cacheStart = cached.start; cache = cached.data
                        return
                    }
                    representation = pin.current ?? representation
                    try fetch(at: offset, requestedBytes: requestedBytes,
                              remainingTimeout: limit - (ProcessInfo.processInfo.systemUptime - began))
                }
            } catch NativeMediaRequestGate.Failure.timedOut { throw Failure.timedOut }
        } else {
            try fetch(at: offset, requestedBytes: requestedBytes, remainingTimeout: limit - (ProcessInfo.processInfo.systemUptime - began))
        }
    }

    private func fetch(at offset: Int64, requestedBytes: Int, remainingTimeout: TimeInterval) throws {
        guard remainingTimeout > 0 else { throw Failure.timedOut }
        let deadline = ProcessInfo.processInfo.systemUptime + remainingTimeout
        // Session generations repeatedly need the same probe/cue/caption bytes.
        // Aligned, validator-pinned blocks avoid redownloading an overlapping
        // megabyte for each GOP. Ordinary independent readers keep exact ranges.
        // An adaptive decoder must not align a resumed read backwards into
        // earlier, unavailable media when widening its window. Existing fixed
        // session readers retain their aligned-block cache behaviour.
        let amount = isOpeningRead ? openingAmount(at: offset, requestedBytes) : pieceBytes(at: offset)
        // If an origin has returned only the prefix of an aligned block,
        // requesting that same aligned start could never reach the next byte.
        // A piece that starts small starts where it is read: bytes before the
        // place asked for would only make the viewer wait.
        let canAlign = alignsRanges && openingPieceBytes == nil && representationPin?.allowsBackwardAlignment == true
        let start = canAlign ? offset / Int64(amount) * Int64(amount) : offset
        let (end, overflow) = start.addingReportingOverflow(Int64(amount - 1))
        guard !overflow else { throw Failure.invalidSeek }

        // Keep the permit, cursor, validator and deadline for the whole
        // refill, including an exact-offset read following a short prefix.
        var retries = 0
        func receive(from start: Int64) throws {
            let result: NativeMediaRangeRequest.ResultBytes
            while true {
                do {
                    result = try requestRange(start: start, end: end, deadline: deadline, canRetry: retries < 2)
                    break
                } catch let failure as Failure {
                    guard retries < 2 else { throw failure }
                    var delay = retries == 0 ? 0.15 : 0.30
                    switch failure {
                    case .truncatedResponse, .transport, .timedOut: break
                    case .gatewayUnavailable(let seconds?): delay = max(delay, TimeInterval(seconds))
                    default: throw failure
                    }
                    guard deadline - ProcessInfo.processInfo.systemUptime > delay else { throw failure }
                    retries += 1
                    _ = retryWake.wait(timeout: .now() + delay)
                    try checkTerminal()
                }
            }
            try checkTerminal()
            // A piece we cut short ourselves says nothing about the server.
            let shortened = !result.cut && Int64(result.bytes.count) < min(end, result.representation.length - 1) - start + 1
            try representationPin?.accept(result.representation, shortened: shortened)
            representation = result.representation
            representationPin?.remember(result.bytes, at: start, opening: isOpeningRead)
            cacheStart = start
            cache = result.bytes
            if isOpeningRead { openingRun = (start + Int64(result.bytes.count), amount) }
            noteRun(from: start, asked: amount, result)
        }
        try receive(from: start)
        if offset - start >= Int64(cache.count), let length = representation?.length {
            guard offset <= length else { throw Failure.invalidSeek }
            // The first valid prefix didn't reach this seek. Ask once at
            // the exact position, within the original permit and byte range.
            if offset < length { try receive(from: offset) }
        }
    }

    /// Reading that goes on past the first megabyte is no longer a look at the header. At 60 Mbit/s the first pictures
    /// lie across 4 MB, and at 32 KB an answer each 2 s of film took 250 requests, 11 s at 40 ms (measured). They also
    /// filled every slot of the pin, so what the last piece had read ahead was fetched again. A piece doubles only
    /// after the one before was read to its end, so never more is asked for in vain than was used.
    private func openingAmount(at offset: Int64, _ requestedBytes: Int) -> Int {
        let least = min(requestedBytes, readAheadBytes)
        guard offset >= Self.openingBytes, let openingRun, openingRun.end == offset else { return least }
        return max(least, min(openingRun.bytes * 2, chunkBytes))
    }

    /// The first piece after an opening or a seek is small, so its picture
    /// comes at once; pieces grow while reading goes on from where one ended.
    private func pieceBytes(at offset: Int64) -> Int {
        guard let openingPieceBytes else { return readAheadBytes }
        let restarts = stateLock.withLock { defer { abandoned = false }; return abandoned }
        if restarts { runs.removeAll() }
        let wanted = min(runs.last { $0.end == offset }?.bytes ?? restartBytes ?? openingPieceBytes, readAheadBytes)
        guard let lastPace, let seconds = filmInHand?() else { return wanted }
        return min(wanted, Self.pieceBytes(inHand: seconds, opening: openingPieceBytes, rate: lastPace.rate, answer: lastPace.answer))
    }

    /// The most a piece may hold when so many seconds of film are in hand: what comes in half of them. Nothing of a
    /// piece can be used before all of it is here, so at twice a film's bitrate a 4 MB piece stopped a film with less
    /// than two seconds left. Never so little that waiting for answers takes more than a tenth of the time: that
    /// would slow the link itself down.
    static func pieceBytes(inHand seconds: TimeInterval, opening: Int, rate: Double, answer: TimeInterval) -> Int {
        let time = max(0.25, 12 * answer, max(0, seconds) * 0.5 - answer)
        return max(opening, Int(min(Double(maximumChunkBytes), rate * time)))
    }

    /// A piece doubles only while its bytes come within a second. Nothing of a
    /// piece can be used before all of it is here, so one that takes longer
    /// than the film it holds would stop the film. A server that is slow to
    /// answer gets larger pieces, or the waiting would eat the link.
    private func noteRun(from start: Int64, asked: Int, _ result: NativeMediaRangeRequest.ResultBytes) {
        guard let openingPieceBytes else { return }
        let took = pieceTimes?() ?? (answer: result.answer, body: result.body)
        if !result.cut {
            lastPace = (Double(result.bytes.count) / max(took.body, 0.001), took.answer)
            restartBytes = Self.restartPieceBytes(after: result.bytes.count, opening: openingPieceBytes, limit: readAheadBytes,
                                                  answer: took.answer, body: took.body)
        }
        runs.removeAll { $0.end == start }
        if runs.count >= 4 { runs.removeFirst() }
        runs.append((start + Int64(result.bytes.count),
                     Self.nextPieceBytes(after: asked, opening: openingPieceBytes, limit: readAheadBytes,
                                         answer: took.answer, body: took.body)))
    }

    static func nextPieceBytes(after bytes: Int, opening: Int, limit: Int, answer: TimeInterval, body: TimeInterval) -> Int {
        let brisk = max(1, 4 * answer)
        if body < brisk { return min(bytes * 2, limit) }
        return body > 3 * brisk ? max(bytes / 2, opening) : bytes
    }

    /// On a fast link the wait is the server's answer, not the bytes: a seek
    /// asks for as much as arrives in the time one more answer would take.
    static func restartPieceBytes(after bytes: Int, opening: Int, limit: Int, answer: TimeInterval, body: TimeInterval) -> Int {
        let pace = Double(bytes) / max(body, 0.001)
        return max(opening, Int(min(Double(limit), pace * min(answer, 0.25))))
    }

    private func requestRange(start: Int64, end: Int64, deadline: TimeInterval, canRetry: Bool = false) throws -> NativeMediaRangeRequest.ResultBytes {
        try checkTerminal()
        guard PlayerStreamURLPolicy.permitsResolvedDestination(stream) else { throw Failure.blockedDestination }
        let now = ProcessInfo.processInfo.systemUptime
        var requestDeadline = deadline
        if let budget = metadataBudget {
            guard budget.remaining > 0, now < budget.deadline else { throw MetadataBudgetError.exceeded }
            metadataBudget?.remaining -= 1
            requestDeadline = min(deadline, budget.deadline)
        }
        let remainingTimeout = requestDeadline - now
        guard remainingTimeout > 0 else { throw Failure.timedOut }
        var request = URLRequest(url: stream.streamURL)
        request.timeoutInterval = remainingTimeout
        for (name, value) in PlayerStreamURLPolicy.sanitizedPlaybackRequestHeaders(stream.requestHeaders) {
            request.setValue(value, forHTTPHeaderField: name)
        }
        request = HTTPSensitiveRequestPolicy.isolated(request)
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        request.setValue("bytes=\(start)-\(end)", forHTTPHeaderField: "Range")
        if let representation { request.setValue(representation.validator.ifRangeValue, forHTTPHeaderField: "If-Range") }
        let load = NativeMediaRangeRequest(stream: stream, start: start, end: end,
                                          previous: representation)
        stateLock.lock()
        let failure = terminalFailure
        if failure == nil { activeRequest = load }
        // Set since this piece's size was chosen: it was meant for the old place.
        let settles = abandoned
        stateLock.unlock()
        if let failure { throw failure }
        if settles { load.settleForWhatArrived() }
        defer {
            stateLock.lock()
            if activeRequest === load { activeRequest = nil }
            stateLock.unlock()
        }
        do {
            let result = try load.fetch(request, deadline: requestDeadline, canRetry: canRetry, session: session, router: router)
            delivery?.ended(load.course, nil)
            return result
        } catch {
            delivery?.ended(load.course, error as? Failure ?? .transport)
            // Even a failed body can have fully validated headers. Pin the
            // first response before retrying, never cache its partial bytes.
            if let checked = load.validatedRepresentation {
                try representationPin?.accept(checked, shortened: false)
                representation = checked
            }
            throw error
        }
    }
}

struct NativeMediaRangeResponse {
    struct Representation: Equatable {
        let length: Int64
        let validator: NativeMediaRangeValidator
    }
    let representation: Representation
    let count: Int

    init(response: HTTPURLResponse, start: Int64, end: Int64, previous: Representation?) throws {
        typealias Failure = NativeMediaHTTPRangeReader.Failure
        switch response.statusCode {
        case 401, 403, 404, 410:
            // This response says nothing about the source's range or codec
            // support. Do not consume its body or retry the denied URL.
            throw Failure.linkUnavailable
        case 429, 502, 503, 504:
            throw Failure.gatewayUnavailable(retryAfterSeconds: Self.gatewayRetryDelay(response))
        case 200:
            // An If-Range mismatch normally returns the full representation.
            // A bare 200 could also mean the server ignored Range. Only a
            // comparable changed validator distinguishes the two; neither
            // response is allowed to deliver its body to the range reader.
            if let previous, response.value(forHTTPHeaderField: "Content-Range") == nil,
               (response.value(forHTTPHeaderField: "Content-Encoding") ?? "identity").lowercased() == "identity",
               let validator = NativeMediaRangeValidator.validated(response),
               validator.provesReplacement(of: previous.validator) {
                throw Failure.changedRepresentation
            }
            throw Failure.unsupportedRange
        default: break
        }
        guard response.statusCode == 206 else { throw Failure.unsupportedRange }
        if let encoding = response.value(forHTTPHeaderField: "Content-Encoding"), encoding.lowercased() != "identity" {
            throw Failure.invalidResponse
        }
        guard let raw = response.value(forHTTPHeaderField: "Content-Range"), raw.hasPrefix("bytes ") else { throw Failure.invalidRange }
        let components = raw.dropFirst(6).split(separator: "/", omittingEmptySubsequences: false)
        guard components.count == 2, let total = Self.number(components[1]), total > 0 else { throw Failure.invalidRange }
        let bounds = components[0].split(separator: "-", omittingEmptySubsequences: false)
        guard bounds.count == 2, let first = Self.number(bounds[0]), let last = Self.number(bounds[1]),
              first == start, last >= first, last <= min(end, total - 1) else { throw Failure.invalidRange }
        let amount = last - first + 1
        guard amount <= NativeMediaHTTPRangeReader.maximumChunkBytes else { throw Failure.responseTooLarge }
        if let declared = response.value(forHTTPHeaderField: "Content-Length") {
            guard Self.number(Substring(declared)) == amount else { throw Failure.invalidRange }
        }
        guard let validator = NativeMediaRangeValidator.validated(response) else {
            throw Failure.missingValidator
        }
        let representation = Representation(length: total, validator: validator)
        guard previous == nil || previous == representation else { throw Failure.changedRepresentation }
        self.representation = representation
        count = Int(amount)
    }

    private static func number(_ text: Substring) -> Int64? {
        guard !text.isEmpty, text.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
        return Int64(text)
    }

    private static func gatewayRetryDelay(_ response: HTTPURLResponse) -> Int64? {
        guard let header = response.value(forHTTPHeaderField: "Retry-After") else { return 0 }
        // Keep the startup budget short and never retry sooner than requested.
        // Longer delays, absolute dates and ambiguous values surface as interruptions.
        let value = header.trimmingCharacters(in: CharacterSet(charactersIn: " \t"))
        guard let seconds = number(value[...]), seconds <= 1 else { return nil }
        return seconds
    }
}

/// Not private, so that a test can put its answers in an exact order.
final class NativeMediaRangeRequest: @unchecked Sendable {
    typealias Failure = NativeMediaHTTPRangeReader.Failure
    struct ResultBytes { let representation: NativeMediaRangeResponse.Representation; let bytes: Data
        /// Shorter than the answer, because nobody waits for the rest.
        var cut = false
        /// Seconds until the server answered, and until the last byte after that.
        var answer: TimeInterval = 0, body: TimeInterval = 0
    }
    private let stream: StreamInfo
    private let start: Int64
    private let end: Int64
    private let previous: NativeMediaRangeResponse.Representation?
    private let lock = NSLock()
    private let completed = DispatchSemaphore(value: 0)
    private var result: Result<ResultBytes, Failure>?
    private var response: NativeMediaRangeResponse?
    private var rejectedGatewayResponse: Failure?
    private var bytes = Data()
    private var task: URLSessionDataTask?

    init(stream: StreamInfo, start: Int64, end: Int64,
         previous: NativeMediaRangeResponse.Representation?) {
        self.stream = stream; self.start = start; self.end = end
        self.previous = previous
    }

    private var interruption: Failure?
    private var settles = false
    /// We ended the task ourselves. Remembered, because bytes already on their
    /// way may still land after it and leave too little to be worth stopping.
    private var stopped = false
    /// Less than this is let through: a stopped answer costs a new connection.
    private static let worthStopping = 128 * 1_024
    private var noted = NativeOpeningDelivery.Course()
    /// Trace only: when the server connected and answered, and what it sent.
    var course: NativeOpeningDelivery.Course { lock.withLock { noted } }
    var validatedRepresentation: NativeMediaRangeResponse.Representation? { lock.withLock { response?.representation } }

    func fetch(_ request: URLRequest, deadline: TimeInterval, canRetry: Bool,
               session: URLSession, router: NativeMediaRangeRouter) throws -> ResultBytes {
        let task = session.dataTask(with: request)
        router.register(task: task, request: self)
        defer { router.remove(task: task) }
        lock.lock()
        if let interruption {
            lock.unlock()
            task.cancel()
            throw interruption
        }
        self.task = task
        noted.began = ProcessInfo.processInfo.systemUptime
        lock.unlock()
        task.resume()
        let remaining = max(0, deadline - ProcessInfo.processInfo.systemUptime)
        // Reserve time to recover from a hung request, not only a URLSession
        // timeout. Never start a second request before didCompleteWithError.
        let attempt = canRetry && remaining > 2 ? remaining / 2 : remaining
        if completed.wait(timeout: .now() + attempt) == .timedOut {
            interrupt(.timedOut)
            if completed.wait(timeout: .now() + max(0, deadline - ProcessInfo.processInfo.systemUptime)) == .timedOut {
                finish(.failure(.timedOut))
            }
        }
        return try lock.withLock { try result!.get() }
    }

    func cancel() { interrupt(.cancelled) }

    /// End with the bytes that are here, or with the first that come. The
    /// request still ends only once its connection does, like every other.
    func settleForWhatArrived() {
        lock.lock()
        settles = true
        let task = taskToStop()
        lock.unlock()
        task?.cancel()
    }

    /// Under `lock`. The task to cancel, if the rest is worth stopping.
    private func taskToStop() -> URLSessionDataTask? {
        guard settles, !stopped, let task, let response, !bytes.isEmpty,
              response.count - bytes.count > Self.worthStopping else { return nil }
        stopped = true
        return task
    }

    private func interrupt(_ reason: Failure) {
        lock.lock()
        interruption = reason
        let task = self.task
        lock.unlock()
        task?.cancel()
    }

    private func finish(_ result: Result<ResultBytes, Failure>) {
        lock.lock()
        guard self.result == nil else { lock.unlock(); return }
        self.result = result
        let task = self.task
        self.task = nil
        bytes = Data()
        lock.unlock()
        task?.cancel()
        completed.signal()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        finish(.failure(.redirected))
        completionHandler(nil)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        lock.withLock {
            noted.answered = ProcessInfo.processInfo.systemUptime
            noted.status = (response as? HTTPURLResponse)?.statusCode
        }
        do {
            guard let http = response as? HTTPURLResponse, http.url == stream.streamURL else { throw Failure.blockedDestination }
            let checked = try NativeMediaRangeResponse(response: http, start: start, end: end, previous: previous)
            lock.lock()
            let stopped = result != nil
            if !stopped { self.response = checked }
            lock.unlock()
            completionHandler(stopped ? .cancel : .allow)
        } catch {
            let failure = error as? Failure ?? .invalidResponse
            if case .gatewayUnavailable(retryAfterSeconds: _?) = failure {
                // The error body is never permitted. Wait for the rejected
                // task to finish before opening the replacement range.
                lock.withLock { if result == nil { rejectedGatewayResponse = failure } }
            } else {
                finish(.failure(failure))
            }
            completionHandler(.cancel)
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.lock()
        guard result == nil, let response else { lock.unlock(); return }
        guard data.count <= response.count - bytes.count else {
            lock.unlock()
            finish(.failure(.responseTooLarge))
            return
        }
        bytes.append(data)
        noted.bytes += data.count
        let stopping = taskToStop()
        lock.unlock()
        stopping?.cancel()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
        guard let last = metrics.transactionMetrics.last else { return }
        let connection: NativeOpeningDelivery.Connection
        if last.isReusedConnection { connection = .reused }
        else if let start = last.connectStartDate, let end = last.connectEndDate { connection = .made(end.timeIntervalSince(start)) }
        else { connection = .unfinished }
        lock.withLock { noted.connection = connection }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        lock.lock()
        guard result == nil else { lock.unlock(); return }
        let result: Result<ResultBytes, Failure>
        if let interruption {
            result = .failure(interruption)
        } else if let rejectedGatewayResponse {
            result = .failure(rejectedGatewayResponse)
        } else if stopped, (error as? URLError)?.code == .cancelled, let response {
            result = .success(ResultBytes(representation: response.representation, bytes: bytes, cut: true))
        } else if let error {
            result = .failure((error as? URLError)?.code == .timedOut ? .timedOut : .transport)
        } else if let response, bytes.count == response.count {
            let answered = noted.answered ?? noted.began
            result = .success(ResultBytes(representation: response.representation, bytes: bytes, answer: answered - noted.began,
                                          body: ProcessInfo.processInfo.systemUptime - answered))
        } else {
            result = .failure(.truncatedResponse)
        }
        lock.unlock()
        finish(result)
    }
}

/// One isolated URLSession per source preserves connection reuse. Late delegate
/// messages are routed by task identity, never to the next range's accumulator.
final class NativeMediaRangeRouter: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var requests: [Int: NativeMediaRangeRequest] = [:]
    func register(task: URLSessionTask, request: NativeMediaRangeRequest) { lock.withLock { requests[task.taskIdentifier] = request } }
    func remove(task: URLSessionTask) { lock.withLock { requests[task.taskIdentifier] = nil } }
    private func request(for task: URLSessionTask) -> NativeMediaRangeRequest? { lock.withLock { requests[task.taskIdentifier] } }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        guard let target = self.request(for: task) else { completionHandler(nil); return }
        target.urlSession(session, task: task, willPerformHTTPRedirection: response, newRequest: request, completionHandler: completionHandler)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard let target = request(for: dataTask) else { completionHandler(.cancel); return }
        target.urlSession(session, dataTask: dataTask, didReceive: response, completionHandler: completionHandler)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        request(for: dataTask)?.urlSession(session, dataTask: dataTask, didReceive: data)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
        request(for: task)?.urlSession(session, task: task, didFinishCollecting: metrics)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        request(for: task)?.urlSession(session, task: task, didCompleteWithError: error)
    }
}
