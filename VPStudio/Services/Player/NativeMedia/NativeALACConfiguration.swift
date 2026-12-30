import Foundation

/// The bounded single-element mono/stereo layout used by indexed A_ALAC
/// tracks. The cookie and coded packet declare sample counts, not timestamps.
struct NativeALACConfiguration {
    enum Failure: Error { case unsupported }
    let sampleRate: Int32
    let channels: Int32
    let bitDepth: Int32
    let frameSamples: Int32
    private let packetLimit: Int
    private let specificConfig: Data
    private static let fullBox = Data([0, 0, 0, 36, 0x61, 0x6C, 0x61, 0x63, 0, 0, 0, 0])
    static let demuxCookieLength = 36

    init(_ codecPrivate: Data) throws {
        // Matroska carries the 24-byte config. FFmpeg wraps that config
        // when handing the stream to a decoder.
        guard codecPrivate.count == 24
            || (codecPrivate.count == Self.demuxCookieLength && codecPrivate.starts(with: Self.fullBox))
        else { throw Failure.unsupported }
        specificConfig = Data(codecPrivate.suffix(24))
        let bytes = Array(specificConfig)
        func word(_ offset: Int) -> UInt32 {
            bytes[offset..<offset + 4].reduce(0) { ($0 << 8) | UInt32($1) }
        }
        let frames = word(0), rate = word(20), maximum = word(12)
        // Retain the authored clock through 192 kHz. The rendition worker
        // resamples to film-rate AAC only after decoding the original grid.
        guard bytes[4] == 0, [16, 24].contains(bytes[5]), (1...2).contains(bytes[9]),
              (512...4_096).contains(frames), [44_100, 48_000, 88_200, 96_000, 176_400, 192_000].contains(rate),
              maximum <= 32 * 1_024 else { throw Failure.unsupported }
        sampleRate = Int32(rate)
        channels = Int32(bytes[9])
        bitDepth = Int32(bytes[5])
        frameSamples = Int32(frames)
        packetLimit = maximum == 0 ? 32 * 1_024 : Int(maximum)
    }

    func matchesDemuxCookie(_ bytes: Data) -> Bool { bytes == Self.fullBox + specificConfig }

    func validateMatroska(_ track: NativeMatroskaCueCatalog.Track, sampleRate: Int32, channels: Int32) throws {
        guard track.type == 2, track.codecID == "A_ALAC",
              sampleRate == self.sampleRate, channels == self.channels,
              track.audioSampleRate == Double(sampleRate), track.audioChannels == Int(channels),
              track.audioBitDepth.map({ $0 == Int(bitDepth) }) ?? true,
              track.audioOutputSampleRate.map({ $0 == Double(sampleRate) }) ?? true,
              track.codecDelayNanoseconds == 0, track.seekPreRollNanoseconds == 0 else { throw Failure.unsupported }
    }

    func packetSamples(prefix: Data, packetBytes: Int) throws -> Int32 {
        guard packetBytes >= 4, packetBytes <= packetLimit, prefix.count >= 3 else { throw Failure.unsupported }
        let bytes = Array(prefix.prefix(7))
        let channelElement = channels == 1 ? 0 : 1
        guard Int(bytes[0] >> 5) == channelElement else { throw Failure.unsupported }
        // After the element/tag and reserved bits: an explicit-size flag,
        // two extra-bit flags, a compression flag, then a 32-bit sample count.
        guard bytes[2] & 0x10 != 0 else { return frameSamples }
        guard packetBytes >= 7, bytes.count == 7 else { throw Failure.unsupported }
        let count = (UInt32(bytes[2] & 1) << 31) | (UInt32(bytes[3]) << 23) | (UInt32(bytes[4]) << 15)
            | (UInt32(bytes[5]) << 7) | (UInt32(bytes[6]) >> 1)
        guard count > 0, count <= UInt32(frameSamples) else { throw Failure.unsupported }
        return Int32(count)
    }
}
