import Foundation

/// FFmpeg's empty fragmented sample table omits AAC roll groups. Without
/// them, native readers may assume 2112 priming samples instead of honoring
/// the encoder's explicit edit. Add the dependency to each actual fragment.
enum NativeAACPriming {
    enum Failure: Error { case invalidFragment, tooLarge }

    /// Authored one-AU AAC-LC lead on a millisecond Matroska clock. The
    /// source-global presentation stays put while each served tfdt moves to
    /// a track-local decode clock. Both edits are measured in exact samples.
    struct PacketCopyEdit: Sendable, Equatable {
        static let sampleRate: UInt32 = 48_000
        static let skip: UInt32 = 1_024
        let originalDecodeStart: UInt32
        var validPresentationStart: UInt32 { originalDecodeStart + Self.skip }

        init?(sourceDecodeStart: Int64, sourceShift: Int64, delayNanoseconds: Int64) {
            guard (-22 ... -21).contains(sourceDecodeStart), (0...2_000).contains(sourceShift),
                  (21_333_333...21_333_334).contains(delayNanoseconds),
                  sourceDecodeStart + sourceShift >= 0 else { return nil }
            originalDecodeStart = UInt32((sourceDecodeStart + sourceShift) * 48)
        }
    }

    static func preservingPacketCopyLead(_ initialization: Data, edit: PacketCopyEdit) throws -> Data {
        guard initialization.count <= 4 * 1_024 * 1_024 - 48 else { throw Failure.tooLarge }
        let reader = Reader(data: initialization)
        let top = try reader.boxes(in: 0..<initialization.count)
        guard top.map(\.type) == ["ftyp", "moov"] else { throw Failure.invalidFragment }
        let movie = try reader.boxes(in: top[1].payload)
        func single(_ type: String, in boxes: [Reader.Box]) throws -> Reader.Box {
            let matches = boxes.filter { $0.type == type }
            guard matches.count == 1 else { throw Failure.invalidFragment }
            return matches[0]
        }
        let track = try single("trak", in: movie)
        let children = try reader.boxes(in: track.payload)
        let header = try single("mvhd", in: movie)
        let media = try single("mdia", in: children)
        let clock = try single("mdhd", in: reader.boxes(in: media.payload))
        guard children.first?.type == "tkhd", !children.contains(where: { $0.type == "edts" }),
              try reader.integer(at: header.payload.lowerBound, in: header.payload) >> 24 == 0,
              try reader.integer(at: header.payload.lowerBound + 16, in: header.payload) == 0,
              try reader.integer(at: clock.payload.lowerBound, in: clock.payload) >> 24 == 0,
              try reader.integer(at: clock.payload.lowerBound + 12, in: clock.payload) == PacketCopyEdit.sampleRate
        else { throw Failure.invalidFragment }
        let time = box("edts", box("elst", integer(0) + integer(2)
            + integer(edit.validPresentationStart) + integer(.max) + integer(0x0001_0000)
            + integer(0) + integer(PacketCopyEdit.skip) + integer(0x0001_0000)))
        var movieHeader = reader.bytes(header.payload)
        movieHeader.replaceSubrange(12..<16, with: integer(PacketCopyEdit.sampleRate))
        let editedTrack = box("trak", reader.bytes(children[0].range) + time
            + reader.bytes(children[0].range.upperBound..<track.payload.upperBound))
        let moov = box("moov", movie.reduce(into: Data()) { result, child in
            switch child.type {
            case "mvhd": result += box("mvhd", movieHeader)
            case "trak": result += editedTrack
            default: result += reader.bytes(child.range)
            }
        })
        return reader.bytes(top[0].range) + moov
    }

    static func preservingPacketCopyLead(_ fragment: Data, edit: PacketCopyEdit, maximumBytes: Int) throws -> Data {
        let timing = try NativeFragmentTiming(fragment: fragment)
        let rebased = timing.decodeTime - Int64(edit.originalDecodeStart)
        guard rebased >= 0, fragment.count <= maximumBytes else { throw Failure.invalidFragment }
        let reader = Reader(data: fragment)
        let top = try reader.boxes(in: 0..<fragment.count)
        guard top.map(\.type) == ["moof", "mdat"],
              let track = try reader.boxes(in: top[0].payload).first(where: { $0.type == "traf" }),
              let clock = try reader.boxes(in: track.payload).first(where: { $0.type == "tfdt" })
        else { throw Failure.invalidFragment }
        let full = try reader.integer(at: clock.payload.lowerBound, in: clock.payload)
        let width = full == 0 ? 4 : full == 0x0100_0000 ? 8 : 0
        guard width != 0, clock.payload.count == width + 4, width != 4 || rebased <= Int64(UInt32.max)
        else { throw Failure.invalidFragment }
        let value = UInt64(rebased)
        let bytes = (0..<width).reversed().map { UInt8(truncatingIfNeeded: value >> (8 * $0)) }
        var result = fragment
        result.replaceSubrange((result.startIndex + clock.payload.lowerBound + 4)..<(result.startIndex + clock.payload.upperBound), with: bytes)
        return try addingDecoderPreroll(to: result, maximumBytes: maximumBytes)
    }

    /// A proved zero-start ISO track still needs an explicit identity edit.
    /// Omission can let the native parser infer priming that wasn't authored.
    /// Zero duration in a fragmented init leaves the endpoint to its media.
    static func untrimmedInitialization(_ initialization: Data) throws -> Data {
        guard initialization.count <= 4 * 1_024 * 1_024 - 36 else { throw Failure.tooLarge }
        let reader = Reader(data: initialization)
        let top = try reader.boxes(in: 0..<initialization.count)
        guard top.map(\.type) == ["ftyp", "moov"] else { throw Failure.invalidFragment }
        let movie = try reader.boxes(in: top[1].payload)
        let tracks = movie.filter { $0.type == "trak" }
        guard tracks.count == 1, let track = tracks.first else { throw Failure.invalidFragment }
        let children = try reader.boxes(in: track.payload)
        guard children.first?.type == "tkhd", !children.contains(where: { $0.type == "edts" })
        else { throw Failure.invalidFragment }
        let edit = box("edts", box("elst", integer(0) + integer(1) + integer(0) + integer(0) + integer(0x0001_0000)))
        let trackWithEdit = box("trak", reader.bytes(children[0].range) + edit
            + reader.bytes(children[0].range.upperBound..<track.payload.upperBound))
        let moov = box("moov", movie.reduce(into: Data()) {
            $0 += $1.type == "trak" ? trackWithEdit : reader.bytes($1.range)
        })
        return reader.bytes(top[0].range) + moov
    }

    /// Source-global tfdt values already include the encoder lead. Keep the
    /// same explicit edit for every generation, never a new empty time edit.
    static func sourceGlobalInitialization(_ initialization: Data, sampleRate: Int32, encoderDelay: Int32) throws -> Data {
        guard initialization.count <= 4 * 1_024 * 1_024, sampleRate > 0,
              encoderDelay > 0, encoderDelay <= 65_536 else { throw Failure.invalidFragment }
        let reader = Reader(data: initialization)
        guard try reader.boxes(in: 0..<initialization.count).map(\.type) == ["ftyp", "moov"] else { throw Failure.invalidFragment }
        func find(_ path: [String]) throws -> Reader.Box {
            var range = 0..<initialization.count
            var result: Reader.Box?
            for type in path {
                let matches = try reader.boxes(in: range).filter { $0.type == type }
                guard matches.count == 1 else { throw Failure.invalidFragment }
                result = matches[0]; range = matches[0].payload
            }
            guard let result else { throw Failure.invalidFragment }
            return result
        }
        for path in [["moov", "mvhd"], ["moov", "trak", "mdia", "mdhd"]] {
            let box = try find(path), version = try reader.integer(at: box.payload.lowerBound, in: box.payload) >> 24
            guard version <= 1,
                  try reader.integer(at: box.payload.lowerBound + (version == 0 ? 12 : 20), in: box.payload) == UInt32(sampleRate) else {
                throw Failure.invalidFragment
            }
        }
        let edit = try find(["moov", "trak", "edts", "elst"]), start = edit.payload.lowerBound
        guard edit.payload.count == 20, try reader.integer(at: start, in: edit.payload) == 0,
              try reader.integer(at: start + 4, in: edit.payload) == 1,
              try reader.integer(at: start + 8, in: edit.payload) == 0,
              try reader.integer(at: start + 12, in: edit.payload) == 0,
              try reader.integer(at: start + 16, in: edit.payload) == 0x0001_0000 else { throw Failure.invalidFragment }
        var result = initialization
        result.replaceSubrange((result.startIndex + start + 12)..<(result.startIndex + start + 16), with: integer(UInt32(encoderDelay)))
        return result
    }

    static func addingDecoderPreroll(to fragment: Data, maximumBytes: Int) throws -> Data {
        guard maximumBytes >= 54, fragment.count <= min(maximumBytes - 54, 64 * 1_024 * 1_024 - 54) else { throw Failure.tooLarge }
        let timing = try NativeFragmentTiming(fragment: fragment)
        let reader = Reader(data: fragment)
        let top = try reader.boxes(in: 0..<fragment.count)
        guard top.map(\.type) == ["moof", "mdat"],
              let media = top.last,
              let moof = top.first(where: { $0.type == "moof" }) else { throw Failure.invalidFragment }
        let children = try reader.boxes(in: moof.payload)
        guard children.map(\.type) == ["mfhd", "traf"],
              let traf = children.first(where: { $0.type == "traf" }) else { throw Failure.invalidFragment }
        let entries = try reader.boxes(in: traf.payload)
        guard entries.allSatisfy({ ["tfhd", "tfdt", "trun"].contains($0.type) }),
              let header = entries.first(where: { $0.type == "tfhd" }),
              try reader.integer(at: header.payload.lowerBound, in: header.payload) & 0x02_0001 == 0x02_0000 else {
            throw Failure.invalidFragment
        }
        let description = box("sgpd", integer(0x0100_0000) + Data("roll".utf8) + integer(2) + integer(1) + Data([255, 255]))
        let mapping = box("sbgp", integer(0) + Data("roll".utf8) + integer(1) + integer(UInt32(timing.sampleCount)) + integer(1))
        let groups = description + mapping
        var track = Data()
        for entry in entries {
            if entry.type == "trun" {
                guard try reader.integer(at: entry.payload.lowerBound, in: entry.payload) & 1 != 0 else { throw Failure.invalidFragment }
                let offset = try reader.integer(at: entry.payload.lowerBound + 8, in: entry.payload)
                guard offset >= media.payload.lowerBound - moof.range.lowerBound,
                      offset < media.payload.upperBound - moof.range.lowerBound,
                      offset <= UInt32(Int(Int32.max) - groups.count) else { throw Failure.invalidFragment }
                var payload = reader.bytes(entry.payload)
                payload.replaceSubrange(8..<12, with: integer(offset + UInt32(groups.count)))
                track += box("trun", payload)
            } else { track += reader.bytes(entry.range) }
        }
        let replacement = box("traf", track + groups)
        let movie = box("moof", children.reduce(into: Data()) { result, child in
            result += child.type == "traf" ? replacement : reader.bytes(child.range)
        })
        return top.reduce(into: Data()) { result, entry in
            result += entry.type == "moof" ? movie : reader.bytes(entry.range)
        }
    }

    private static func integer(_ value: UInt32) -> Data {
        Data((0..<4).map { UInt8((value >> ((3 - $0) * 8)) & 255) })
    }

    private static func box(_ type: String, _ payload: Data) -> Data {
        integer(UInt32(payload.count + 8)) + Data(type.utf8) + payload
    }

    private struct Reader {
        struct Box { let type: String; let range: Range<Int>; let payload: Range<Int> }
        let data: Data

        func bytes(_ range: Range<Int>) -> Data {
            data.subdata(in: (data.startIndex + range.lowerBound)..<(data.startIndex + range.upperBound))
        }

        func integer(at offset: Int, in range: Range<Int>) throws -> UInt32 {
            guard offset >= range.lowerBound, offset <= range.upperBound, range.upperBound - offset >= 4 else { throw Failure.invalidFragment }
            return (offset..<(offset + 4)).reduce(0) { ($0 << 8) | UInt32(data[data.startIndex + $1]) }
        }

        func boxes(in range: Range<Int>) throws -> [Box] {
            var cursor = range.lowerBound, result: [Box] = []
            while cursor < range.upperBound {
                let size = Int(try integer(at: cursor, in: range))
                guard result.count < 256, size >= 8, size <= range.upperBound - cursor else { throw Failure.invalidFragment }
                let type = String(decoding: bytes((cursor + 4)..<(cursor + 8)), as: UTF8.self)
                result.append(Box(type: type, range: cursor..<(cursor + size), payload: (cursor + 8)..<(cursor + size)))
                cursor += size
            }
            return result
        }
    }
}
