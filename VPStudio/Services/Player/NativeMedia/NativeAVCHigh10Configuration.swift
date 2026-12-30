import Foundation

/// The original AVC configuration is a private source identity. Only the
/// converted, 10-bit HEVC initialization can be published as an HLS track.
struct NativeAVCHigh10Configuration: Equatable, Sendable {
    enum Failure: Error { case unsupported }
    static let profile: UInt8 = 110
    let bytes: Data

    init(_ data: Data) throws {
        guard (15...65_536).contains(data.count) else { throw Failure.unsupported }
        let bytes = [UInt8](data)
        guard bytes[0] == 1, bytes[1] == Self.profile, bytes[4] == 0xff,
              bytes[5] & 0xe0 == 0xe0 else { throw Failure.unsupported }
        var cursor = 6
        func readNALs(_ count: Int, type: UInt8) throws -> [Range<Int>] {
            var units: [Range<Int>] = []
            for _ in 0..<count {
                guard bytes.count - cursor >= 2 else { throw Failure.unsupported }
                let length = Int(bytes[cursor]) << 8 | Int(bytes[cursor + 1]); cursor += 2
                guard length > 0, length <= bytes.count - cursor,
                      bytes[cursor] & 0x9f == type else { throw Failure.unsupported }
                units.append(cursor..<(cursor + length))
                cursor += length
            }
            return units
        }
        let sequences = try readNALs(Int(bytes[5] & 31), type: 7)
        guard !sequences.isEmpty, sequences.allSatisfy({ sequence in
            sequence.count >= 5 && bytes[(sequence.lowerBound + 1)..<(sequence.lowerBound + 4)].elementsEqual(bytes[1...3])
        }), cursor < bytes.count, bytes[cursor] > 0 else { throw Failure.unsupported }
        let pictures = Int(bytes[cursor]); cursor += 1
        _ = try readNALs(pictures, type: 8)
        // The AVC record's extension must authenticate 4:2:0 and ten bits
        // for both components. FFmpeg's probed decoder profile and pixel
        // format are independently checked by the conversion owner.
        guard bytes.count - cursor >= 4, bytes[cursor] == 0xfd,
              bytes[cursor + 1] == 0xfa, bytes[cursor + 2] == 0xfa else { throw Failure.unsupported }
        let extensions = Int(bytes[cursor + 3]); cursor += 4
        _ = try readNALs(extensions, type: 13)
        guard cursor == bytes.count else { throw Failure.unsupported }
        self.bytes = data
    }
}
