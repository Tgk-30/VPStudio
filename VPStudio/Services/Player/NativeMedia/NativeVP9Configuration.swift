import Foundation

/// Private source staging only. VP9 must be converted before native publication.
struct NativeVP9Configuration: Equatable, Sendable {
    enum Failure: Error { case malformed, unsupported }
    let profile: Int
    let level: Int
    let bitDepth: Int
    let chroma: Int
    let primaries: Int
    let transfer: Int
    let matrix: Int

    init(_ record: Data) throws {
        // vpcC FullBox v1, with no initialization payload for VP9.
        guard record.count == 12 else { throw Failure.malformed }
        let bytes = [UInt8](record)
        guard bytes[0...3].elementsEqual([1, 0, 0, 0]), bytes[10] == 0, bytes[11] == 0 else { throw Failure.malformed }
        profile = Int(bytes[4]); level = Int(bytes[5]); bitDepth = Int(bytes[6] >> 4)
        chroma = Int(bytes[6] >> 1 & 7)
        primaries = Int(bytes[7]); transfer = Int(bytes[8]); matrix = Int(bytes[9])
        guard ((profile == 0 && bitDepth == 8) || (profile == 2 && bitDepth == 10)),
              Self.levels.contains(level), chroma <= 1, bytes[6] & 1 == 0 else { throw Failure.unsupported }
    }

    func validateMatroska(_ metadata: Data) throws {
        guard metadata.count <= 1_024 else { throw Failure.malformed }
        let bytes = [UInt8](metadata)
        var cursor = 0, seen = Set<UInt8>()
        while cursor < bytes.count {
            guard bytes.count - cursor >= 3 else { throw Failure.malformed }
            let id = bytes[cursor], length = Int(bytes[cursor + 1]), value = Int(bytes[cursor + 2])
            guard (1...4).contains(id), length == 1, seen.insert(id).inserted else { throw Failure.unsupported }
            switch id {
            case 1: guard value == profile else { throw Failure.unsupported }
            // Container level is an authored upper bound. FFmpeg's staging
            // writer may estimate a smaller one; it is not a bitstream level.
            case 2: guard value > 0, Self.levels.contains(value) else { throw Failure.unsupported }
            case 3: guard value == bitDepth else { throw Failure.unsupported }
            default: guard value == chroma else { throw Failure.unsupported }
            }
            cursor += 3
        }
    }

    var codec: String {
        String(format: "vp09.%02d.%02d.%02d.%02d.%02d.%02d.%02d.00", profile, level, bitDepth, chroma, primaries, transfer, matrix)
    }

    private static let levels = Set([0, 10, 11, 20, 21, 30, 31, 40, 41, 50, 51, 52, 60, 61, 62])
}
