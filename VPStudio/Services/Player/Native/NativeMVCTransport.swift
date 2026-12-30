import Foundation

/// A second cursor over a pinned clip. libavformat's AVC parser cannot
/// identify picture boundaries in a dependent-only PID (type 20 slices).
/// Never feed it into the primary AVC decoder, or demux the audio twice.
final class NativeMVCTransport {
    struct PES {
        let pts: Int64
        var payload: [UInt8]
        let expected: Int?
    }

    private static let page = 192 * 1_024
    private static let wrap: Int64 = 0x1_ffff_ffff
    private let file: NativeDiscFile
    private var position: Int64 = 0
    private var buffer = [UInt8]()
    private var cursor = 0
    private var counter: UInt8?
    private var partial: PES?
    private var started = false

    init(file: NativeDiscFile) { self.file = file }

    /// Header, packet start, data range. Reject protection on every read,
    /// including unrelated PIDs, before inspecting any elementary data.
    private static func header(_ data: [UInt8], _ at: Int) throws -> (pid: Int, start: Bool, range: Range<Int>)? {
        let p = at + 4, end = at + 192
        guard end <= data.count, data[p] == 0x47, data[p + 3] & 0xc0 == 0 else {
            throw NativeDiscSource.Failure.encrypted
        }
        let flags = data[p + 3]
        guard flags & 0x10 != 0 else { return nil }
        let pid = Int(data[p + 1] & 31) << 8 | Int(data[p + 2])
        guard pid == 0x1012 || pid == 0x1011 else { return nil }
        let begin = p + 4 + (flags & 0x20 == 0 ? 0 : 1 + Int(data[p + 4]))
        guard begin < end, data[p + 1] & 0x80 == 0 else { throw NativeMVCFallback.incomplete }
        return (pid, data[p + 1] & 0x40 != 0, begin..<end)
    }

    static func pes(_ data: [UInt8], range: Range<Int>) throws -> PES {
        let p = range.lowerBound
        guard range.count >= 14, data[p] == 0, data[p + 1] == 0, data[p + 2] == 1,
              data[p + 3] & 0xf0 == 0xe0 || data[p + 3] == 0xfd,
              data[p + 6] & 0xc0 == 0x80, data[p + 7] & 0x80 != 0,
              data[p + 8] >= 5 else { throw NativeMVCFallback.incomplete }
        guard data[p + 6] & 0x30 == 0 else { throw NativeDiscSource.Failure.encrypted }
        let first = p + 9 + Int(data[p + 8]), t = p + 9
        let size = Int(data[p + 4]) << 8 | Int(data[p + 5])
        guard first <= range.upperBound, size == 0 || size > first - p - 6,
              data[t] >> 4 == data[p + 7] >> 6,
              data[t] & 1 == 1, data[t + 2] & 1 == 1, data[t + 4] & 1 == 1 else {
            throw NativeMVCFallback.incomplete
        }
        func part(_ i: Int) -> Int64 { Int64(data[i]) << 7 | Int64(data[i + 1] >> 1) }
        let pts = Int64(data[t] >> 1 & 7) << 30 | part(t + 1) << 15 | part(t + 3)
        return PES(pts: pts, payload: Array(data[first..<range.upperBound]),
                   expected: size > 0 ? size - (first - p - 6) : nil)
    }

    /// Sample near a byte offset, bounded even in a long unclocked gap.
    /// SSIF alternates large extents, so either view can locate the clock.
    private func probe(at offset: Int64, requireOther: Bool) throws -> (pos: Int64, pts: Int64)? {
        var start = offset / 192 * 192
        for _ in 0..<(requireOther ? 64 : 4) {
            guard start < file.length else { return nil }
            let data = try file.read(at: start, count: min(Self.page, Int(file.length - start)))
            for i in stride(from: 0, to: data.count, by: 192) {
                guard let packet = try Self.header(data, i), packet.start,
                      packet.pid == 0x1012 || !requireOther else { continue }
                let stamp = try Self.pes(data, range: packet.range).pts
                return (start + Int64(i), stamp)
            }
            start += Int64(data.count)
        }
        return nil
    }

    func verify() throws {
        guard try probe(at: 0, requireOther: true) != nil else { throw NativeMVCFallback.incomplete }
    }

    static func distance(_ lhs: Int64, _ rhs: Int64) -> Int64 {
        ((lhs &- rhs &+ (1 << 32)) & wrap) - (1 << 32)
    }

    private func reposition(at target: Int64) throws {
        var lo: Int64 = 0, hi = file.length
        if file.length > Self.page * 8, let head = try probe(at: 0, requireOther: false),
           Self.distance(target, head.pts) > 180_000 {
            // Seek behind the target, leaving room for reordered pictures.
            for _ in 0..<24 where hi - lo > Self.page * 4 {
                let mid = lo + (hi - lo) / 2
                guard let point = try probe(at: mid, requireOther: false), point.pos < hi else { break }
                if Self.distance(target, point.pts) > 90_000 { lo = point.pos } else { hi = mid }
            }
        }
        position = max(0, lo - Int64(Self.page * 2))
        started = true
    }

    private func next(through limit: Int64, cancelled: () -> Bool) throws -> PES? {
        while true {
            if cursor >= buffer.count {
                guard position < file.length else {
                    defer { partial = nil }
                    if let p = partial, let n = p.expected, p.payload.count != n { throw NativeMVCFallback.incomplete }
                    return partial
                }
                guard position < limit, !cancelled() else { throw NativeMVCFallback.incomplete }
                buffer = try file.read(at: position, count: min(Self.page, Int(file.length - position)))
                cursor = 0
                position += Int64(buffer.count)
            }
            let offset = cursor
            cursor += 192
            guard let packet = try Self.header(buffer, offset), packet.pid == 0x1012 else { continue }
            let cc = buffer[offset + 7] & 15
            if let counter, cc != (counter + 1) & 15 { throw NativeMVCFallback.incomplete }
            counter = cc
            if packet.start {
                let preceding = partial
                partial = try Self.pes(buffer, range: packet.range)
                if let preceding {
                    guard preceding.expected == nil else { throw NativeMVCFallback.incomplete }
                    return preceding
                }
            } else if partial != nil {
                partial?.payload.append(contentsOf: buffer[packet.range])
            }
            guard let size = partial?.payload.count else { continue }
            guard size <= 4 * 1_024 * 1_024 else { throw NativeMVCFallback.incomplete }
            if let count = partial?.expected, size >= count {
                guard size == count else { throw NativeMVCFallback.incomplete }
                defer { partial = nil }
                return partial
            }
        }
    }

    /// A Blu-ray video PES starts an access unit. Match by the full 33-bit PTS,
    /// never "next available frame". After initial positioning both streams are
    /// in the same decode order, including B pictures.
    func read(pts: Int64, cancelled: () -> Bool) throws -> [NativeMVCNAL] {
        let first = !started
        if first { try reposition(at: pts) }
        let limit = position + 32 * 1_024 * 1_024
        for _ in 0..<(first ? 512 : 1) {
            guard let packet = try next(through: limit, cancelled: cancelled) else { break }
            if Self.distance(packet.pts, pts) == 0 {
                return try packet.payload.withUnsafeBufferPointer { try NativeMVCNAL.split($0, lengthSize: 0) }
            }
        }
        throw NativeMVCFallback.incomplete
    }
}

/// Keeps the grant alive even when session teardown overlaps a read.
final class NativeMVCDiscView {
    private let source: NativeDiscInput
    private var index: Int?
    private var transport: NativeMVCTransport?
    var origin: Int64 = 0
    var baseIsRight: Bool { source.timeline?.playlist.baseIsRight ?? false }

    init(_ source: NativeDiscInput) throws {
        self.source = source
        guard let file = source.companions[0] else { throw NativeMVCFallback.incomplete }
        try NativeMVCTransport(file: file).verify()
    }

    func reset() { index = nil; transport = nil }

    func read(pts: Int64, cancelled: () -> Bool) throws -> [NativeMVCNAL] {
        var clip = 0, raw = pts &+ origin
        if let list = source.timeline?.playlist {
            guard let i = list.items.lastIndex(where: { $0.start * 2 <= pts }) else { throw NativeMVCFallback.incomplete }
            clip = i
            let item = list.items[i]
            raw = pts - item.start * 2 + item.input * 2
            if let view = list.companions[i] {
                raw += (view.input - view.sync) * 2
                guard raw >= view.input * 2, raw < view.output * 2 else { throw NativeMVCFallback.incomplete }
            }
        }
        if clip != index {
            guard let file = source.companions[clip] else { throw NativeMVCFallback.incomplete }
            transport = NativeMVCTransport(file: file)
            index = clip
        }
        guard let transport else { throw NativeMVCFallback.incomplete }
        return try transport.read(pts: raw, cancelled: cancelled)
    }
}
