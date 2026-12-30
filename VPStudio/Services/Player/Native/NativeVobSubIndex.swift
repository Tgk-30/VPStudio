import Foundation

/// A selected .idx can supply timing, canvas and palette, never a path.
/// Persist only these numeric fields with the viewer's selected SUB bytes.
struct NativeVobSubIndex {
    private typealias Failure = ExternalSubtitlePreparationError
    private static let magic = Array("VPSUB1\n".utf8)
    private(set) var size = (width: 720, height: 576)
    private(set) var stream: UInt8?
    private(set) var palette: String?
    private(set) var timestamps: [Int: Int64] = [:]

    private init(index: String, subSize: Int) throws {
        var preferred: UInt8?
        var active: UInt8?
        let lines = index.split(whereSeparator: \.isNewline)
        guard lines.count <= 50_000 else { throw Failure.tooLarge }
        for row in lines {
            try Task.checkCancellation()
            guard row.utf8.count <= 1_024 else { throw Failure.invalidPair }
            let line = row.trimmingCharacters(in: .whitespaces).lowercased()
            guard let separator = line.firstIndex(of: ":") else { continue }
            let key = line[..<separator]
            let value = line[line.index(after: separator)...].trimmingCharacters(in: .whitespaces)
            switch key {
            case "size":
                let fields = value.split(separator: "x")
                guard fields.count == 2, let w = Int(fields[0]), let h = Int(fields[1]),
                      (1...4_096).contains(w), (1...2_160).contains(h) else { throw Failure.invalidPair }
                size = (w, h)
            case "palette":
                let entries = value.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
                guard entries.count == 16, entries.allSatisfy({ $0.utf8.count == 6 && $0.allSatisfy(\.isHexDigit) }) else {
                    throw Failure.invalidPair
                }
                palette = entries.joined(separator: ", ")
            case "langidx":
                if let n = UInt8(value), n < 32 { preferred = n + 0x20 }
            case "id":
                guard let suffix = value.components(separatedBy: "index:").last,
                      let n = UInt8(suffix.trimmingCharacters(in: .whitespaces)), n < 32 else { throw Failure.invalidPair }
                active = n + 0x20
                if stream == nil { stream = preferred ?? active }
            case "timestamp":
                guard active == stream else { continue }
                let pair = value.components(separatedBy: ",")
                guard pair.count == 2 else { throw Failure.invalidPair }
                let clock = pair[0].split(separator: ":", omittingEmptySubsequences: false)
                let address = pair[1].trimmingCharacters(in: .whitespaces)
                guard clock.count == 4, let h = Int64(clock[0]), (0...168).contains(h),
                      let m = Int64(clock[1]), (0...59).contains(m), let s = Int64(clock[2]), (0...59).contains(s),
                      let ms = Int64(clock[3]), (0...999).contains(ms), address.hasPrefix("filepos:"),
                      let offset = Int(address.dropFirst(8).trimmingCharacters(in: .whitespaces), radix: 16),
                      (0..<subSize).contains(offset), timestamps[offset] == nil else { throw Failure.invalidPair }
                timestamps[offset] = (((h * 60 + m) * 60 + s) * 1_000 + ms) * 90
                guard timestamps.count <= SubtitleParser.maximumCueCount else { throw Failure.tooLarge }
            default: continue
            }
        }
        guard !timestamps.isEmpty else { throw Failure.invalidPair }
    }

    static func pair(sub: Data, index: Data) throws -> Data {
        guard sub.starts(with: [0, 0, 1, 0xba]), index.count <= 1_024 * 1_024 else { throw Failure.invalidPair }
        let parsed = try Self(index: String(decoding: index, as: UTF8.self), subSize: sub.count)
        var header = "size: \(parsed.size.width)x\(parsed.size.height)\n"
        if let palette = parsed.palette { header += "palette: \(palette)\n" }
        if let stream = parsed.stream { header += "id: --, index: \(stream - 0x20)\n" }
        for (offset, ticks) in parsed.timestamps.sorted(by: { $0.key < $1.key }) {
            let ms = ticks / 90
            header += "timestamp: \(ms / 3600000):\(ms / 60000 % 60):\(ms / 1000 % 60):\(ms % 1000), filepos: \(String(offset, radix: 16))\n"
        }
        let data = Data(magic) + Data(header.utf8) + Data([0]) + sub
        guard data.count <= SubtitleParser.maximumInputBytes else { throw Failure.tooLarge }
        return data
    }

    static func unpack(_ data: Data) throws -> (Self?, [UInt8]) {
        guard data.starts(with: magic) else { return (nil, Array(data)) }
        let body = data.dropFirst(magic.count)
        guard let end = body.prefix(1_024 * 1_024).firstIndex(of: 0) else { throw Failure.invalidPair }
        let bytes = Array(body[body.index(after: end)...])
        guard bytes.starts(with: [0, 0, 1, 0xba]) else { throw Failure.invalidPair }
        let index = try Self(index: String(decoding: body[..<end], as: UTF8.self), subSize: bytes.count)
        return (index, bytes)
    }
}
