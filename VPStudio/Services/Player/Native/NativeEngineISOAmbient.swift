import Foundation

/// FFmpeg 6.1's MOV demuxer exposes the track ID, not the amve sample
/// entry. Read just this HLG track's box via the same pinned cursor. Never
/// scan media payloads, open a URL or leave the AVIO buffer out of sync.
enum NativeEngineISOAmbient {
    private enum Failure: Error { case missing }
    private struct Box {
        var name: String
        var payload: Range<Int64>
    }

    static func read(trackID: Int32, from reader: any NativeMediaByteReader) throws -> Data? {
        ambient(in: try sampleEntryBoxes(trackID: trackID, names: ["amve"], from: reader))
    }

    /// A valid `amve` payload among boxes already read from the sample entry.
    static func ambient(in boxes: [String: Data]) -> Data? {
        guard let payload = boxes["amve"], payload.count == 8 else { return nil }
        return NativeHEVCParameterSets.isValidAmbientEnvironment(payload) ? payload : nil
    }

    /// One read of a sample entry: the boxes found and how many pages
    /// (seek + read of up to 32 KB each) it took.
    struct EntryRead: Sendable {
        var boxes: [String: Data] = [:]
        var pages = 0
    }

    /// The named child boxes of an HEVC track's sample entry (`hvc1`, `hev1`,
    /// `dvh1`, `dvhe`), each at most 16 KB (one read page), through the same pinned cursor.
    /// Empty when the track or its entry isn't there.
    static func sampleEntryBoxes(trackID: Int32, names: Set<String>,
                                 from reader: any NativeMediaByteReader) throws -> [String: Data] {
        try sampleEntry(trackID: trackID, names: names, from: reader).boxes
    }

    static func sampleEntry(trackID: Int32, names: Set<String>,
                            from reader: any NativeMediaByteReader) throws -> EntryRead {
        guard trackID > 0 else { return EntryRead() }
        let original = try reader.seek(to: 0, relativeTo: SEEK_CUR)
        var result = EntryRead()
        do { result.boxes = try inspect(trackID: UInt32(trackID), names: names, reader: reader, pages: &result.pages) }
        catch Failure.missing { result.boxes = [:] }
        catch {
            _ = try? reader.seek(to: original, relativeTo: SEEK_SET)
            throw error
        }
        guard try reader.seek(to: original, relativeTo: SEEK_SET) == original else { throw NativeSourceFailure.changed }
        return result
    }

    private static func inspect(trackID: UInt32, names: Set<String>, reader: any NativeMediaByteReader,
                                pages: inout Int) throws -> [String: Data] {
        let total = try reader.size()
        guard total >= 16, total < Int64.max / 2 else { return [:] }
        var base: Int64 = -1, page = Data(), boxes = 0
        func bytes(_ offset: Int64, _ count: Int, in range: Range<Int64>) throws -> Data {
            guard range.contains(offset), Int64(count) <= range.upperBound - offset else { throw Failure.missing }
            if offset < base || offset + Int64(count) > base + Int64(page.count) {
                guard pages < 8 else { throw Failure.missing }
                pages += 1
                guard try reader.seek(to: offset, relativeTo: SEEK_SET) == offset else { throw Failure.missing }
                base = offset
                let length = Int(min(32_768, total - offset))
                page = Data(count: length)
                try page.withUnsafeMutableBytes { raw in
                    guard let address = raw.bindMemory(to: UInt8.self).baseAddress else { throw Failure.missing }
                    var filled = 0
                    while filled < length {
                        let amount = try reader.read(into: address + filled, count: length - filled)
                        guard amount > 0, amount <= length - filled else { throw Failure.missing }
                        filled += amount
                    }
                }
            }
            let index = Int(offset - base)
            return page.subdata(in: index..<(index + count))
        }
        func find(_ name: String, in range: Range<Int64>, from start: Int64? = nil) throws -> Box {
            var cursor = start ?? range.lowerBound
            while cursor < range.upperBound {
                guard boxes < 256 else { throw Failure.missing }
                boxes += 1
                let header = try bytes(cursor, 8, in: range)
                let type = String(decoding: header.suffix(4), as: UTF8.self)
                var size = header.prefix(4).reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
                let prefix: Int64 = size == 1 ? 16 : 8
                if size == 1 { size = try bytes(cursor + 8, 8, in: range).reduce(0) { $0 << 8 | UInt64($1) } }
                guard size >= UInt64(prefix), size <= UInt64(range.upperBound - cursor) else { throw Failure.missing }
                let next = cursor + Int64(size)
                if name == type || name.isEmpty { return Box(name: type, payload: (cursor + prefix)..<next) }
                cursor = next
            }
            throw Failure.missing
        }

        let movie = try find("moov", in: 0..<total).payload
        var position = movie.lowerBound
        while position < movie.upperBound {
            let track = try find("trak", in: movie, from: position).payload
            position = track.upperBound
            let header = try find("tkhd", in: track).payload
            let version = try bytes(header.lowerBound, 1, in: header)[0]
            guard version <= 1 else { continue }
            let id = try bytes(header.lowerBound + (version == 1 ? 20 : 12), 4, in: header)
            guard id.reduce(UInt32(0), { $0 << 8 | UInt32($1) }) == trackID else { continue }
            var range = track
            for key in ["mdia", "minf", "stbl", "stsd"] { range = try find(key, in: range).payload }
            guard try bytes(range.lowerBound + 4, 4, in: range) == Data([0, 0, 0, 1]) else { return [:] }
            let entry = try find("", in: range, from: range.lowerBound + 8)
            guard ["hvc1", "hev1", "dvh1", "dvhe"].contains(entry.name) else { return [:] }
            var found: [String: Data] = [:]
            var cursor = entry.payload.lowerBound + 78
            while cursor < entry.payload.upperBound, found.count < names.count {
                guard let child = try? find("", in: entry.payload, from: cursor) else { break }
                cursor = child.payload.upperBound
                guard names.contains(child.name), found[child.name] == nil, child.payload.count <= 16_384 else { continue }
                found[child.name] = try bytes(child.payload.lowerBound, Int(child.payload.count), in: child.payload)
            }
            return found
        }
        return [:]
    }
}
