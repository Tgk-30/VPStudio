import Foundation

/// Main path only. No menu programs, angle changes, Java, external
/// references are evaluated. Only synchronized MVC sub-paths are followed.
struct NativeDiscPlaylist: Sendable {
    struct Item: Sendable {
        let clip: String
        let input: Int64
        let output: Int64
        let start: Int64
    }

    struct Companion: Sendable {
        let clip: String
        let input: Int64
        let output: Int64
        let sync: Int64
    }

    let baseIsRight: Bool
    let companions: [Int: Companion]
    let items: [Item]
    let ticks: Int64
    let marks: [Int64]
    let languages: [Int32: String]

    init(_ bytes: [UInt8]) throws {
        let invalid = NativeDiscSource.Failure.unrecognized
        func word(_ p: Int) -> Int { Int(bytes[p]) << 8 | Int(bytes[p + 1]) }
        func number(_ p: Int) -> Int { word(p) << 16 | word(p + 2) }
        guard bytes.count >= 40, bytes.starts(with: "MPLS".utf8),
              ["0100", "0200", "0300"].contains(String(decoding: bytes[4..<8], as: UTF8.self)) else { throw invalid }
        let list = number(8), chapter = number(12)
        guard list >= 40, list + 10 <= bytes.count else { throw invalid }
        let end = list + 4 + number(list), count = word(list + 6)
        guard (1...512).contains(count), end <= bytes.count else { throw invalid }
        var cursor = list + 10
        var items = [Item](), total: Int64 = 0
        var languages: [Int32: String] = [:]
        for _ in 0..<count {
            guard cursor + 2 <= end else { throw invalid }
            let n = word(cursor), p = cursor + 2
            guard n >= 32, p + n <= end, bytes[p..<(p + 5)].allSatisfy({ (48...57).contains($0) }),
                  bytes[(p + 5)..<(p + 9)].elementsEqual("M2TS".utf8) else { throw invalid }
            let input = Int64(number(p + 12)), output = Int64(number(p + 16))
            guard output > input else { throw invalid }
            let clip = String(decoding: bytes[p..<(p + 5)], as: UTF8.self)
            items.append(Item(clip: clip, input: input, output: output, start: total))
            total += output - input
            guard total <= 24 * 3_600 * 45_000 else { throw invalid }
            cursor = p + n

            // Skip alternate angles, then read the primary stream table.
            var table = p + 32
            if bytes[p + 10] & 0x10 != 0 {
                guard table + 2 <= cursor, (1...9).contains(bytes[table]) else { throw invalid }
                table += 2 + 10 * (Int(bytes[table]) - 1)
            }
            guard table + 16 <= cursor, word(table) >= 14 else { continue }
            let tableEnd = table + 2 + word(table)
            guard tableEnd <= cursor else { throw invalid }
            let streams = Int(bytes[table + 4]) + Int(bytes[table + 5]) + Int(bytes[table + 6])
            var q = table + 16
            for _ in 0..<streams {
                guard q < tableEnd else { throw invalid }
                let attributes = q + 1 + Int(bytes[q])
                guard attributes < tableEnd else { throw invalid }
                let next = attributes + 1 + Int(bytes[attributes])
                guard next <= tableEnd else { throw invalid }
                defer { q = next }
                guard attributes >= q + 4, bytes[q + 1] == 1, next >= attributes + 5 else { continue }
                let pid = Int32(word(q + 2))
                let type = bytes[attributes + 1]
                let code = attributes + (type == 0x90 ? 2 : 3)
                guard type == 0x90 || (0x80...0x86).contains(type) || type == 0xa1 || type == 0xa2,
                      code + 3 <= next, languages[pid] == nil,
                      bytes[code..<(code + 3)].allSatisfy({ (97...122).contains($0) }) else { continue }
                languages[pid] = String(decoding: bytes[code..<(code + 3)], as: UTF8.self)
            }
        }
        var marks = Set<Int64>()
        if chapter > 0 {
            guard chapter >= end, chapter + 6 <= bytes.count else { throw invalid }
            let n = word(chapter + 4)
            guard n <= 4_096, number(chapter) >= 2 + n * 14,
                  chapter + 4 + number(chapter) <= bytes.count else { throw invalid }
            for i in 0..<n {
                let p = chapter + 6 + i * 14
                let reference = word(p + 2)
                guard bytes[p + 1] == 1, reference < items.count else { continue }
                let item = items[reference]
                let stamp = Int64(number(p + 4))
                if stamp >= item.input && stamp < item.output { marks.insert(item.start + stamp - item.input) }
            }
        }
        // AppInfoPlayList flags; the base defaults to left for older discs.
        baseIsRight = list >= 58 && number(40) >= 14 && 44 + number(40) <= list && bytes[56] & 0x10 != 0
        var views = [Int: Companion]()
        // Optional data must not invalidate a playable main path. Never
        // turn anything except a five-digit M2TS identifier into a path.
        func readSubpaths(at start: Int, count: Int, limit: Int) {
            guard count <= 256 else { return }
            var offset = start
            for _ in 0..<count {
                guard offset + 10 <= limit else { return }
                let next = offset + 4 + number(offset)
                guard next >= offset + 10, next <= limit else { return }
                defer { offset = next }
                guard bytes[offset + 5] == 8 else { continue }
                var sub = offset + 10
                for _ in 0..<Int(bytes[offset + 9]) {
                    guard sub + 2 <= next else { break }
                    let p = sub + 2
                    sub = p + word(sub)
                    guard sub <= next, sub >= p + 27 else { break }
                    let index = word(p + 21)
                    guard index < items.count, views[index] == nil,
                          bytes[p..<(p + 5)].allSatisfy({ (48...57).contains($0) }),
                          bytes[(p + 5)..<(p + 9)].elementsEqual("M2TS".utf8) else { continue }
                    let input = Int64(number(p + 13)), output = Int64(number(p + 17))
                    guard output > input else { continue }
                    views[index] = Companion(clip: String(decoding: bytes[p..<(p + 5)], as: UTF8.self),
                                             input: input, output: output, sync: Int64(number(p + 23)))
                }
            }
        }
        readSubpaths(at: cursor, count: word(list + 8), limit: end)
        let ext = number(16)
        if ext >= end, ext + 12 <= bytes.count {
            let limit = ext + 4 + number(ext)
            if limit <= bytes.count {
                for i in 0..<Int(bytes[ext + 11]) {
                    let e = ext + 12 + 12 * i
                    guard e + 12 <= limit else { break }
                    guard word(e) == 2, word(e + 2) == 2 else { continue }
                    let p = ext + number(e + 4), stop = p + number(e + 8)
                    guard p >= ext + 12, stop <= limit, p + 6 <= stop,
                          number(p) >= 2, p + 4 + number(p) <= stop else { continue }
                    readSubpaths(at: p + 6, count: word(p + 4), limit: p + 4 + number(p))
                    break
                }
            }
        }
        companions = views
        self.items = items
        ticks = total
        self.marks = marks.sorted()
        self.languages = languages
    }

    var chapters: [NativeMediaChapter] {
        marks.enumerated().compactMap { i, start in
            NativeMediaChapter(index: i, title: nil, start: start, end: i + 1 < marks.count ? marks[i + 1] : ticks,
                numerator: 1, denominator: 45_000, duration: Double(ticks) / 45_000)
        }
    }
}

/// A playlist is authoritative, not a sample of clock jumps. The same
/// source timestamp can occur in several clips or in repeated play items.
struct NativeDiscTimeline: Sendable {
    struct Segment: Sendable {
        let bytes: Range<Int64>
        let item: NativeDiscPlaylist.Item
    }
    let playlist: NativeDiscPlaylist
    let segments: [Segment]
    var duration: Double { Double(playlist.ticks) / 45_000 }

    func segment(at second: Double) -> Segment {
        let clock = max(0, min(second, duration)) * 45_000
        return segments.last { Double($0.item.start) <= clock } ?? segments[0]
    }

    func position(at second: Double) -> Int64 {
        guard second.isFinite else { return 0 }
        let clock = max(0, min(second, duration)) * 45_000
        let part = segment(at: second)
        let fraction = (clock - Double(part.item.start)) / Double(part.item.output - part.item.input)
        let offset = Int64(Double(part.bytes.count) * fraction)
        return part.bytes.lowerBound + min(max(0, offset / 192 * 192), Int64(part.bytes.count) - 192)
    }

    /// Match the in/out interval in presentation order. MPEG-TS demux can
    /// unwrap a clock reset by 2^33, so choose the matching clock epoch.
    func shift(position: Int64, presentation: Int64) -> Int64? {
        guard let part = segments.last(where: { $0.bytes.lowerBound <= position }),
              part.bytes.contains(position) else { return nil }
        let stamp = presentation & 0x1_FFFF_FFFF
        guard stamp >= part.item.input * 2, stamp < part.item.output * 2 else { return nil }
        let adjusted = (part.item.start - part.item.input) * 2 + stamp
        let (offset, overflow) = adjusted.subtractingReportingOverflow(presentation)
        return overflow ? nil : offset
    }
}
