import Foundation

/// Bounded Main-profile AV1 configuration for private source staging. AV1 is
/// converted before publication; this is not native AV1 playback admission.
struct NativeAV1Configuration: Sendable, Equatable {
    enum Failure: Error { case invalidConfiguration, unsupported }
    let level: Int
    let highTier: Bool
    let bitDepth: Int
    let chromaPosition: Int

    init(_ configuration: Data) throws {
        guard (4...65_536).contains(configuration.count) else { throw Failure.invalidConfiguration }
        let bytes = [UInt8](configuration)
        guard bytes[0] == 0x81,
              bytes[3] & 0xe0 == 0,
              bytes[3] & 0x10 != 0 || bytes[3] & 0x0f == 0 else { throw Failure.invalidConfiguration }
        guard bytes[1] >> 5 == 0, bytes[2] & 0x30 == 0,
              bytes[2] & 0x0c == 0x0c, bytes[2] & 3 <= 2 else { throw Failure.unsupported }
        level = Int(bytes[1] & 31)
        highTier = bytes[2] & 0x80 != 0
        guard level <= 23 || level == 31, level > 7 || !highTier else { throw Failure.unsupported }
        bitDepth = bytes[2] & 0x40 != 0 ? 10 : 8
        chromaPosition = Int(bytes[2] & 3)
    }

    var codecPrefix: String {
        String(format: "av01.0.%02d%@.%02d", level, highTier ? "H" : "M", bitDepth)
    }

    func codec(primaries: UInt64, transfer: UInt64, matrix: UInt64, fullRange: Bool) -> String {
        codecPrefix + String(format: ".0.11%d.%02llu.%02llu.%02llu.%d", chromaPosition,
            primaries, transfer, matrix, fullRange ? 1 : 0)
    }
}
