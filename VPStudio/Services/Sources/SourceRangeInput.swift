import Foundation
import Synchronization

/// One pinned file shared by independent demux, sniff and preview cursors.
final class SourceRangeInput: NativeSourceInput {
    typealias Fetch = @Sendable (Range<Int64>) async throws -> Data
    let length: Int64
    let chunkBytes: Int
    private let checkMode: @Sendable () throws -> Void
    private let makeFetch: @Sendable () -> Fetch
    private enum Access: Sendable {
        case unbound, saved(MediaSource, MediaSourceStore), removed
    }
    private let access = Mutex(Access.unbound)
    let subtitles: [PreparedExternalSubtitle]
    let markers: [ServerSkipMarker]

    convenience init(length: Int64, chunkBytes: Int = 4 * 1024 * 1024,
                     subtitles: [PreparedExternalSubtitle] = [], markers: [ServerSkipMarker] = [],
                     checkMode: @escaping @Sendable () throws -> Void = {},
                     fetch: @escaping Fetch) throws {
        try self.init(length: length, chunkBytes: chunkBytes, subtitles: subtitles, markers: markers,
                      checkMode: checkMode, makeFetch: { fetch })
    }

    init(length: Int64, chunkBytes: Int = 4 * 1024 * 1024,
         subtitles: [PreparedExternalSubtitle], markers: [ServerSkipMarker] = [],
         checkMode: @escaping @Sendable () throws -> Void,
         makeFetch: @escaping @Sendable () -> Fetch) throws {
        guard length > 0, (1...4 * 1024 * 1024).contains(chunkBytes) else { throw SourceIssue.range }
        self.length = length
        self.subtitles = subtitles
        self.markers = markers
        self.chunkBytes = chunkBytes
        self.checkMode = checkMode
        self.makeFetch = makeFetch
    }

    /// Attach once, without replacing the input identity used for resume and
    /// previews. Each cursor checks on a cache miss, not on every demux read.
    func bind(to source: MediaSource, store: MediaSourceStore) throws {
        try access.withLock { state in
            guard case .unbound = state else { throw SourceIssue.changed }
            state = .saved(source, store)
        }
    }

    fileprivate var isRemoved: Bool {
        access.withLock { state in
            if case .removed = state { return true }
            return false
        }
    }

    private func checkAccess() async throws {
        switch access.withLock({ $0 }) {
        case .unbound: break
        case .removed: throw SourceIssue.sourceRemoved
        case .saved(let source, let store):
            do { try await store.requireSaved(source) }
            catch SourceIssue.sourceRemoved {
                // Revocation is terminal for this binding, even if the viewer
                // subsequently adds another source at the same address.
                access.withLock { $0 = .removed }
                throw SourceIssue.sourceRemoved
            }
        }
        try checkMode()
    }

    func makeReader() throws -> any NativeMediaByteReader { Cursor(input: self) }

    @MainActor
    func installSubtitles(in engine: VPPlayerEngine) {
        engine.serverSkipMarkers = markers
        for prepared in subtitles {
            _ = try? engine.addPreparedExternalSubtitle(prepared, key: prepared.localFileTrackKey)
        }
    }

    func stream(for item: SourceItem) throws -> StreamInfo {
        guard item.playable, let url = URL(string: "https://\(UUID().uuidString).invalid/\(UUID().uuidString)") else {
            throw SourceIssue.unsupported
        }
        let stream = StreamInfo(streamURL: url, quality: .unknown, codec: .unknown, audio: .unknown, source: .unknown,
                                hdr: .sdr, fileName: item.name, sizeBytes: length, debridService: "sources")
        return stream.withSourceInput(self)
    }

    static func http(_ client: SourceHTTP, request: URLRequest, expectedSize: Int64?,
                     query: [String: String] = [:], subtitles: [PreparedExternalSubtitle] = [],
                     markers: [ServerSkipMarker] = []) async throws -> SourceRangeInput {
        try await validatedHTTP(expectedSize: expectedSize, subtitles: subtitles, markers: markers,
                                checkMode: { try client.origin.checkMode() }) { range, validator in
            var read = request
            read.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
            read.setValue("bytes=\(range.lowerBound)-\(range.upperBound - 1)", forHTTPHeaderField: "Range")
            read.setValue(validator, forHTTPHeaderField: "If-Range")
            return try await client.send(read, maximum: range.count, status: 206, query: query)
        }
    }

    /// The provider builds a fresh request per transfer so expiring grants
    /// need not be captured in either the stream or the reader factory.
    static func validatedHTTP(expectedSize: Int64?, subtitles: [PreparedExternalSubtitle],
                              markers: [ServerSkipMarker] = [], checkMode: @escaping @Sendable () throws -> Void,
                              fetch: @escaping @Sendable (Range<Int64>, String?) async throws -> SourceResponse)
        async throws -> SourceRangeInput {
        let first = try await fetch(0..<1, nil)
        guard let content = first.http.value(forHTTPHeaderField: "Content-Range"), content.hasPrefix("bytes 0-0/"),
              let length = Int64(content.dropFirst("bytes 0-0/".count)), length > 0, first.data.count == 1,
              (first.http.value(forHTTPHeaderField: "Content-Encoding") ?? "identity").lowercased() == "identity",
              let validator = NativeMediaRangeValidator.validated(first.http) else { throw SourceIssue.range }
        if let expectedSize, length != expectedSize { throw SourceIssue.changed }
        return try SourceRangeInput(length: length, subtitles: subtitles, markers: markers, checkMode: checkMode) { range in
            let response = try await fetch(range, validator.ifRangeValue)
            guard NativeMediaRangeValidator.validated(response.http) == validator else { throw SourceIssue.changed }
            let expected = "bytes \(range.lowerBound)-\(range.upperBound - 1)/\(length)"
            guard response.http.value(forHTTPHeaderField: "Content-Range") == expected,
                  (response.http.value(forHTTPHeaderField: "Content-Encoding") ?? "identity").lowercased() == "identity",
                  response.data.count == range.count else { throw SourceIssue.range }
            return response.data
        }
    }

    /// NativeMediaByteReader has one worker per cursor. Only cancellation is
    /// concurrent. Never hold the cancellation lock while waiting for I/O.
    private final class Cursor: NativeMediaByteReader, @unchecked Sendable {
        let input: SourceRangeInput
        private var offset: Int64 = 0
        private var start: Int64 = 0
        private var buffer = Data()
        private let lock = NSLock()
        private var fetch: Fetch?
        private var terminalFailure: NativeSourceFailure = .cancelled
        private var pending: Transfer?

        init(input: SourceRangeInput) {
            self.input = input
            fetch = input.makeFetch()
        }
        deinit { cancel() }

        func cancel() {
            let load = lock.withLock {
                fetch = nil
                return pending
            }
            load?.cancel()
        }

        func size() throws -> Int64 {
            try lock.withLock { if fetch == nil { throw terminalFailure } }
            return input.length
        }

        func seek(to delta: Int64, relativeTo origin: Int32) throws -> Int64 {
            let length = try size()
            let base: Int64
            switch origin {
            case SEEK_SET: base = 0
            case SEEK_CUR: base = offset
            case SEEK_END: base = length
            default: throw NativeSourceFailure.invalidSeek
            }
            let (target, overflow) = base.addingReportingOverflow(delta)
            guard !overflow, (0...length).contains(target) else { throw NativeSourceFailure.invalidSeek }
            offset = target
            return target
        }

        func read(into output: UnsafeMutablePointer<UInt8>, count: Int) throws -> Int {
            guard !Thread.isMainThread, count > 0 else { throw NativeSourceFailure.invalidSeek }
            let length = try size()
            let needsFetch = offset < length && (offset < start || offset - start >= buffer.count)
            if needsFetch {
                let end = offset + min(length - offset, Int64(input.chunkBytes))
                let load = Transfer()
                let fetch = try lock.withLock {
                    guard let fetch = self.fetch else { throw NativeSourceFailure.cancelled }
                    pending = load
                    return fetch
                }
                defer { lock.withLock { pending = nil } }
                let block: Data
                do { block = try load.read(fetch, input: input, range: offset..<end) }
                catch NativeSourceFailure.sourceRemoved {
                    // Release the per-cursor session now, even if the
                    // player retains this reader after surfacing the failure.
                    lock.withLock {
                        terminalFailure = .sourceRemoved
                        self.fetch = nil
                    }
                    throw NativeSourceFailure.sourceRemoved
                }
                guard block.count == end - offset else { throw NativeSourceFailure.rangeUnsupported }
                buffer = block
                start = offset
            } else {
                do { try input.checkMode() } catch { throw NativeSourceFailure.blocked }
                if offset == length { return 0 }
            }
            let position = buffer.startIndex + Int(offset - start)
            let amount = min(count, buffer.endIndex - position)
            buffer.copyBytes(to: output, from: position..<(position + amount))
            offset += Int64(amount)
            return amount
        }
    }

    private final class Transfer: @unchecked Sendable {
        private let ready = DispatchSemaphore(value: 0)
        private let lock = NSLock()
        private var work: Task<Void, Never>?
        private var result: Result<Data, NativeSourceFailure>?

        func cancel() {
            let task = lock.withLock {
                result = .failure(.cancelled)
                return work
            }
            ready.signal()
            task?.cancel()
        }

        func read(_ fetch: @escaping Fetch, input: SourceRangeInput, range: Range<Int64>) throws -> Data {
            lock.withLock {
                guard result == nil else { return }
                work = Task.detached(priority: .userInitiated) { [self] in
                    let value: Result<Data, NativeSourceFailure>
                    do {
                        try Task.checkCancellation()
                        try await input.checkAccess()
                        try Task.checkCancellation()
                        value = .success(try await fetch(range))
                    } catch is CancellationError {
                        value = .failure(.cancelled)
                    } catch {
                        value = .failure(Self.failure(SourceIssue.from(error)))
                    }
                    lock.withLock {
                        if result == nil { result = value }
                        work = nil
                    }
                    ready.signal()
                }
            }
            if ready.wait(timeout: .now() + 32) == .timedOut {
                cancel()
                throw NativeSourceFailure.timedOut
            }
            return try lock.withLock { try (result ?? .failure(.cancelled)).get() }
        }

        private static func failure(_ issue: SourceIssue) -> NativeSourceFailure {
            switch issue {
            case .sourceRemoved: .sourceRemoved
            case .authentication, .permission, .exportAccess: .authentication
            case .missing: .notFound
            case .unavailable: .unreachable
            case .slow: .timedOut
            case .range, .tooLarge, .invalidResponse: .rangeUnsupported
            case .changed: .changed
            default: .blocked
            }
        }
    }
}

extension StreamInfo {
    var savedSourceWasRemoved: Bool { (sourceInput as? SourceRangeInput)?.isRemoved == true }
}

/// Subtitle files beside an opened video, for sources that list a folder
/// (WebDAV, FTP, NFS; cloud drives keep their own copy of this rule). Only the opened file's own folder, the same stem or the stem plus a
/// language (`Film.en.srt`), as SRT, VTT, ASS or SSA. At most 8 files and
/// 4 MiB in all. A sibling that can't be read or parsed is
/// skipped: it never fails the open.
enum SourceSiblingSubtitles {
    static let maximumFiles = 8
    static let maximumBytes = 4 * 1024 * 1024

    static func load(for movie: SourceItem, siblings: [SourceItem], size: (SourceItem) -> Int64?,
                     read: (SourceItem, Int) async throws -> Data) async throws -> [PreparedExternalSubtitle] {
        let stem = (movie.name as NSString).deletingPathExtension.lowercased()
        let parent = (movie.id as NSString).deletingLastPathComponent
        var remaining = maximumBytes
        var attempts = 0
        var tracks = [PreparedExternalSubtitle]()
        for item in siblings {
            try Task.checkCancellation()
            if attempts == maximumFiles || remaining <= 0 { break }
            let name = item.name as NSString
            let base = name.deletingPathExtension.lowercased()
            guard !item.isFolder, item.id != movie.id, let bytes = size(item).flatMap({ Int(exactly: $0) }),
                  bytes > 0, bytes <= remaining,
                  ["srt", "vtt", "ass", "ssa"].contains(name.pathExtension.lowercased()),
                  base == stem || base.hasPrefix(stem + "."),
                  (item.id as NSString).deletingLastPathComponent == parent,
                  (item.id as NSString).lastPathComponent == item.name else { continue }
            attempts += 1
            remaining -= bytes
            do {
                let body = try await read(item, bytes)
                guard body.count == bytes else { continue }
                let language = base.dropFirst(stem.count + 1).split(separator: ".").first.map(String.init) ?? "und"
                let subtitle = Subtitle(id: item.id, language: language, fileName: item.name, url: "",
                                        format: SubtitleFormat.parse(from: item.name))
                tracks.append(try PreparedExternalSubtitle.parseBody(body, source: subtitle))
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                continue
            }
        }
        return tracks
    }
}
