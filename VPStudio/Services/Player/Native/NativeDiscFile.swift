import Foundation

/// File extents within a pinned image, or one extent for a regular file.
/// File data is never extracted to disk.
struct NativeDiscFile: Sendable {
    typealias Failure = NativeDiscSource.Failure
    struct Extent: Sendable {
        let start: Int64
        let length: Int64
    }

    let url: URL
    let pin: NativeMediaFileReader.RepresentationPin
    let length: Int64
    let extents: [Extent]

    init(_ url: URL) throws {
        let reader = try NativeMediaFileReader(url: url)
        self.url = url
        pin = reader.representationPin
        length = try reader.size()
        extents = [Extent(start: 0, length: length)]
    }

    init(image: NativeDiscFile, length: Int64, extents: [Extent]) throws {
        guard length >= 0, length <= image.length, extents.count <= 65_536 else { throw Failure.unrecognized }
        var remaining = length
        var mapped = [Extent]()
        for span in extents where remaining > 0 {
            guard span.start >= 0, span.length > 0, span.start <= image.length - span.length else { throw Failure.unrecognized }
            let take = min(span.length, remaining)
            mapped.append(Extent(start: span.start, length: take))
            remaining -= take
        }
        guard remaining == 0 else { throw Failure.unrecognized }
        url = image.url
        pin = image.pin
        self.length = length
        self.extents = mapped
    }

    func read(at offset: Int64, count: Int) throws -> [UInt8] {
        guard count >= 0, count <= 4 * 1_024 * 1_024, offset >= 0,
              offset <= length - Int64(count) else { throw Failure.unrecognized }
        let reader = try NativeMediaFileReader(url: url, representationPin: pin)
        var result = [UInt8](repeating: 0, count: count)
        var position: Int64 = 0, copied = 0
        for span in extents where copied < count {
            try Task.checkCancellation()
            defer { position += span.length }
            if position + span.length <= offset { continue }
            let local = max(0, offset - position)
            let take = min(Int(span.length - local), count - copied)
            _ = try reader.seek(to: span.start + local, relativeTo: SEEK_SET)
            let end = copied + take
            while copied < end {
                let read = try result.withUnsafeMutableBufferPointer {
                    try reader.read(into: $0.baseAddress! + copied, count: end - copied)
                }
                guard read > 0 else { throw Failure.unrecognized }
                copied += read
            }
        }
        guard copied == count else { throw Failure.unrecognized }
        return result
    }

    /// A short play item may occupy a tiny fraction of a multi-gigabyte
    /// clip. Bound the work to find its portion of the file. Packet PTS
    /// filtering in the pipeline makes the final, frame-order cut.
    func window(for item: NativeDiscPlaylist.Item, budget: inout Int) throws -> Range<Int64> {
        let page = 192 * 512
        guard length > 32 * page else { return 0..<length }
        typealias Sample = (offset: Int64, pts: Int64)
        func samplePage(at start: Int64, last: Bool) throws -> Sample? {
            budget -= page
            guard budget >= 0 else { throw Failure.unrecognized }
            let bytes = try read(at: start, count: page)
            var result: Sample?
            for i in stride(from: 4, to: page, by: 192) {
                guard bytes[i] == 0x47, bytes[i + 3] & 0xc0 == 0 else { throw Failure.encrypted }
                // First byte of video PES on the primary picture PID.
                guard bytes[i + 1] & 0x5f == 0x50, bytes[i + 2] == 0x11, bytes[i + 3] & 0x10 != 0 else { continue }
                let payload = i + 4 + (bytes[i + 3] & 0x20 == 0 ? 0 : 1 + Int(bytes[i + 4]))
                guard payload + 14 <= i + 188, bytes[payload] == 0, bytes[payload + 1] == 0,
                      bytes[payload + 2] == 1, bytes[payload + 7] & 0x80 != 0,
                      bytes[payload + 8] >= 5 else { continue }
                let p = payload + 9
                func pair(_ n: Int) -> Int64 { (Int64(bytes[n]) << 8 | Int64(bytes[n + 1])) >> 1 }
                let pts = Int64(bytes[p] >> 1 & 7) << 30 | pair(p + 1) << 15 | pair(p + 3)
                result = (start + Int64(i - 4), pts)
                if !last { break }
            }
            return result
        }

        // A high-bitrate I picture can span several probe pages. Look
        // a bounded distance inwards for a PES header. Do not scan from
        // the beginning of an unclocked multi-gigabyte transport.
        func sample(at offset: Int64, last: Bool = false) throws -> Sample? {
            var start = min(length - Int64(page), max(0, offset / 192 * 192))
            for _ in 0..<8 {
                guard start >= 0, start <= length - Int64(page) else { break }
                if let point = try samplePage(at: start, last: last) { return point }
                start += last ? -Int64(page) : Int64(page)
            }
            return nil
        }
        guard let head = try sample(at: 0), let tail = try sample(at: length, last: true),
              tail.pts > head.pts else { throw Failure.unrecognized }
        func bounds(_ target: Int64) throws -> (earlier: Int64, later: Int64) {
            var lo = head, hi = tail
            for _ in 0..<20 {
                guard hi.offset - lo.offset > 4 * page else { break }
                let center = lo.offset + (hi.offset - lo.offset) / 2
                guard let point = try sample(at: center), point.offset > lo.offset, point.offset < hi.offset else {
                    break
                }
                if point.pts < target { lo = point } else { hi = point }
            }
            guard hi.offset - lo.offset <= 16 * page else { throw Failure.unrecognized }
            return (lo.offset, hi.offset)
        }
        // Leave a margin for PAT, PMT, reordered pictures and sparse sound.
        let margin = Int64(8 * page)
        let start = item.input * 2 > head.pts + 90_000 ? max(0, try bounds(item.input * 2).earlier - margin) : 0
        let end = item.output * 2 < tail.pts - 90_000 ? min(length, try bounds(item.output * 2).later + margin) : length
        guard start < end else { throw Failure.unrecognized }
        return start..<end
    }

    /// Do not try to process encrypted content. A scrambled transport
    /// header or broken packet sync after a valid unit start is refused.
    func inspectTransport() throws {
        guard length >= 192 * 3, length % 192 == 0 else { throw Failure.unrecognized }
        let b = try read(at: 0, count: min(Int(length), 192 * 64))
        guard b[4] == 0x47 else { throw Failure.unrecognized }
        for p in stride(from: 4, to: b.count, by: 192) {
            guard b[p] == 0x47, b[p + 3] & 0xc0 == 0 else { throw Failure.encrypted }
        }
    }
}

/// The session can disappear while an open or seek reader is unwinding.
/// Balance our own scope only when its final owner goes away.
final class NativeDiscGrant: Sendable {
    let url: URL
    private let scoped: Bool
    init(_ url: URL) {
        self.url = url
        scoped = url.startAccessingSecurityScopedResource()
    }
    deinit { if scoped { url.stopAccessingSecurityScopedResource() } }
}

final class NativeDiscInput: NativeSourceInput {
    struct Part: Sendable {
        let file: NativeDiscFile
        let range: Range<Int64>
        let start: Int64
        let interleaved: Bool
    }

    let grant: NativeDiscGrant
    let parts: [Part]
    let length: Int64
    let timeline: NativeDiscTimeline?
    let hasDependentView: Bool
    let companions: [Int: NativeDiscFile]

    init(grant: NativeDiscGrant, files: [(file: NativeDiscFile, interleaved: Bool)],
         playlist: NativeDiscPlaylist?, hasSeparateView: Bool = false,
         companions: [Int: NativeDiscFile] = [:]) throws {
        guard !files.isEmpty, playlist == nil || playlist?.items.count == files.count else {
            throw NativeDiscSource.Failure.unrecognized
        }
        var parts = [Part](), segments = [NativeDiscTimeline.Segment]()
        var length: Int64 = 0
        var inspected = Set<String>()
        var probeBudget = 64 * 1_024 * 1_024
        for (i, entry) in files.enumerated() {
            let clip = playlist?.items[i].clip ?? ""
            if inspected.insert(clip).inserted { try entry.file.inspectTransport() }
            let begin = length
            let window = try playlist.map { try entry.file.window(for: $0.items[i], budget: &probeBudget) }
                ?? (0..<entry.file.length)
            var filePosition: Int64 = 0
            for extent in entry.file.extents {
                defer { filePosition += extent.length }
                let start = max(filePosition, window.lowerBound)
                let end = min(filePosition + extent.length, window.upperBound)
                guard end > start else { continue }
                let next = length + (end - start)
                guard next <= (1 << 42), parts.count < 100_000 else { throw NativeDiscSource.Failure.unrecognized }
                parts.append(Part(file: entry.file, range: length..<next, start: extent.start + (start - filePosition),
                    interleaved: entry.interleaved))
                length = next
            }
            guard length - begin == window.count else { throw NativeDiscSource.Failure.unrecognized }
            if let item = playlist?.items[i] { segments.append(.init(bytes: begin..<length, item: item)) }
        }
        self.grant = grant
        self.parts = parts
        self.length = length
        self.timeline = playlist.map { .init(playlist: $0, segments: segments) }
        var views = companions
        for (i, entry) in files.enumerated() where entry.interleaved && views[i] == nil {
            views[i] = entry.file
        }
        self.companions = views
        hasDependentView = hasSeparateView || !views.isEmpty
    }

    func makeReader() throws -> any NativeMediaByteReader { Cursor(self) }

    private final class Cursor: NativeMediaByteReader, @unchecked Sendable {
        private let source: NativeDiscInput
        private let lock = NSLock()
        private var cancelled = false
        private var active: NativeMediaFileReader?
        private var position: Int64 = 0
        private var currentPart = -1
        private var staged = [UInt8]()
        private var stageStart: Int64 = -1

        init(_ source: NativeDiscInput) { self.source = source }

        func cancel() {
            let reader = lock.withLock { cancelled = true; return active }
            reader?.cancel()
        }

        private func check() throws {
            if lock.withLock({ cancelled }) { throw NativeSourceFailure.cancelled }
        }

        func size() throws -> Int64 { try check(); return source.length }

        func seek(to offset: Int64, relativeTo origin: Int32) throws -> Int64 {
            try check()
            let base: Int64
            switch origin {
            case SEEK_SET: base = 0
            case SEEK_CUR: base = position
            case SEEK_END: base = source.length
            default: throw NativeSourceFailure.invalidSeek
            }
            let (target, overflow) = base.addingReportingOverflow(offset)
            guard !overflow, (0...source.length).contains(target) else { throw NativeSourceFailure.invalidSeek }
            position = target
            return target
        }

        private func part(at offset: Int64) throws -> Int {
            if currentPart >= 0, source.parts[currentPart].range.contains(offset) { return currentPart }
            var l = 0, h = source.parts.count
            while l < h {
                let m = (l + h) / 2
                if source.parts[m].range.upperBound <= offset { l = m + 1 } else { h = m }
            }
            guard l < source.parts.count else { throw NativeSourceFailure.invalidSeek }
            return l
        }

        private func fill() throws {
            let start = position / 192 * 192
            let span = Int(min(192 * 170, source.length - start))
            let interleaved = source.parts[try part(at: start)].interleaved
            stageStart = -1
            staged = [UInt8](repeating: 0, count: span)
            var copied = 0
            while copied < span {
                try check()
                let location = start + Int64(copied)
                let index = try part(at: location)
                let part = source.parts[index]
                if part.interleaved != interleaved { break }
                if currentPart != index {
                    let reader = try NativeMediaFileReader(url: part.file.url, representationPin: part.file.pin)
                    lock.withLock { active = reader }
                    currentPart = index
                    try check()
                }
                guard let file = active else { throw NativeSourceFailure.changed }
                _ = try file.seek(to: part.start + (location - part.range.lowerBound), relativeTo: SEEK_SET)
                let count = min(span - copied, Int(part.range.upperBound - location))
                let read = try staged.withUnsafeMutableBufferPointer {
                    try file.read(into: $0.baseAddress! + copied, count: count)
                }
                guard read > 0 else { throw NativeSourceFailure.changed }
                copied += read
            }
            guard copied > 0, copied % 192 == 0 else { throw NativeSourceFailure.changed }
            staged.removeLast(span - copied)
            for p in stride(from: 4, to: copied, by: 192) {
                guard staged[p] == 0x47, staged[p + 3] & 0xc0 == 0 else { throw NativeSourceFailure.blocked }
                // Only the independent MVC cursor consumes the second
                // view. Keep all primary packet positions byte-accurate.
                if interleaved, staged[p + 1] & 0x1f == 0x10, staged[p + 2] == 0x12 {
                    staged[p + 1] = 0x1f
                    staged[p + 2] = 0xff
                    staged[p + 3] = 0x10
                    for j in (p + 4)..<(p + 188) { staged[j] = 0xff }
                }
            }
            stageStart = start
        }

        func read(into buffer: UnsafeMutablePointer<UInt8>, count: Int) throws -> Int {
            try check()
            guard count > 0 else { throw NativeSourceFailure.invalidSeek }
            if position == source.length { return 0 }
            do {
                if stageStart < 0 || position < stageStart || position >= stageStart + Int64(staged.count) { try fill() }
                try check()
                let offset = Int(position - stageStart)
                let n = min(count, staged.count - offset)
                staged.withUnsafeBufferPointer { buffer.update(from: $0.baseAddress! + offset, count: n) }
                position += Int64(n)
                return n
            } catch NativeMediaFileReader.Failure.cancelled {
                throw NativeSourceFailure.cancelled
            } catch is NativeMediaFileReader.Failure {
                throw NativeSourceFailure.changed
            }
        }
    }
}
