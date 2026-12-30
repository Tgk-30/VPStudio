import Foundation
import Libavcodec

/// Indexed legacy video can describe a source but never be published as a
/// native HLS track. Only its separately encoded AVC rendition is playable.
enum NativeLegacyVideoFormat: Sendable, Equatable {
    case mpeg2Main, mpeg4Visual

    init?(codecID: AVCodecID) {
        switch codecID {
        case AV_CODEC_ID_MPEG2VIDEO: self = .mpeg2Main
        case AV_CODEC_ID_MPEG4: self = .mpeg4Visual
        default: return nil
        }
    }

    var objectType: UInt8 { self == .mpeg2Main ? 0x61 : 0x20 }
    var privateCodecName: String { self == .mpeg2Main ? "mp4v.61" : "mp4v.20" }

    func matchesMatroskaID(_ id: String) -> Bool {
        switch self {
        case .mpeg2Main: id == "V_MPEG2"
        case .mpeg4Visual: id == "V_MPEG4/ISO/ASP" || id == "V_MPEG4/ISO/SP"
        }
    }

    private static let vfwCodecID = "V_MS/VFW/FOURCC"
    private static let mpeg4FourCCTags = Set(["XVID", "DIVX", "DX50", "FMP4", "MP4V"].flatMap { tag in
        [tag, tag.lowercased()].map { $0.utf8.enumerated().reduce(UInt32(0)) { value, entry in
            value | (UInt32(entry.element) << (entry.offset * 8))
        } }
    })

    static func supportsVFWTag(_ tag: UInt32) -> Bool { mpeg4FourCCTags.contains(tag) }

    static func usesVFWClock(_ parameters: AVCodecParameters) -> Bool {
        parameters.codec_id == AV_CODEC_ID_MPEG4 && supportsVFWTag(parameters.codec_tag)
    }

    /// A VFW ID alone can mean any bitmap or video codec. Match the header
    /// against the demuxer, the coded geometry, and the actual MPEG-4 sequence.
    func canStageMatroska(_ track: NativeMatroskaCueCatalog.Track, probed: AVCodecParameters) -> Bool {
        guard track.type == 1 else { return false }
        if matchesMatroskaID(track.codecID) { return true }
        guard self == .mpeg4Visual, track.codecID == Self.vfwCodecID,
              Self.usesVFWClock(probed), probed.profile == FF_PROFILE_MPEG4_SIMPLE, probed.video_delay == 0,
              let header = Self.bitmapHeader(track.codecPrivate), header.tag == probed.codec_tag,
              header.width == probed.width, header.height == probed.height,
              let actual = probed.extradata, probed.extradata_size == header.sequence.count else { return false }
        return Data(bytes: actual, count: Int(probed.extradata_size)) == header.sequence
    }

    func describesMatroskaSequence(_ track: NativeMatroskaCueCatalog.Track, sequence: Data,
                                  width: Int32, height: Int32) -> Bool {
        guard track.type == 1 else { return false }
        if matchesMatroskaID(track.codecID) { return track.codecPrivate.isEmpty || track.codecPrivate == sequence }
        guard self == .mpeg4Visual, track.codecID == Self.vfwCodecID,
              let header = Self.bitmapHeader(track.codecPrivate)
        else { return false }
        return header.width == width && header.height == height && header.sequence == sequence
    }

    private static func bitmapHeader(_ input: Data) -> (tag: UInt32, width: Int32, height: Int32, sequence: Data)? {
        guard (52...65_576).contains(input.count) else { return nil }
        let bytes = Array(input)
        func le(_ start: Int, width: Int = 4) -> UInt32 {
            (0..<width).reduce(0) { $0 | (UInt32(bytes[start + $1]) << ($1 * 8)) }
        }
        let size = Int(le(0))
        let width = Int32(bitPattern: le(4)), height = Int32(bitPattern: le(8)), tag = le(16)
        let allowedLength = size == 40 || size == bytes.count
            || (size == bytes.count - 1 && size % 2 == 1 && bytes.last == 0)
        guard allowedLength, width > 0, height > 0, le(12, width: 2) == 1, [0, 24].contains(le(14, width: 2)),
              supportsVFWTag(tag), le(32) == 0, le(36) == 0 else { return nil }
        let sequence = bytes[40..<(size == 40 ? bytes.count : size)]
        guard mpeg4Visual.validatesConfiguration(sequence) else { return nil }
        return (tag, width, height, Data(sequence))
    }

    func validatesConfiguration(_ payload: ArraySlice<UInt8>) -> Bool {
        guard payload.count >= 12 else { return false }
        if self == .mpeg2Main { return payload.prefix(4).elementsEqual([0, 0, 1, 0xb3]) }
        guard payload.prefix(4).elementsEqual([0, 0, 1, 0xb0]) else { return false }
        let profileAndLevel = payload[payload.startIndex + 4]
        guard (1...6).contains(profileAndLevel) || [8, 9].contains(profileAndLevel)
            || (0xf0...0xf5).contains(profileAndLevel) else { return false }
        var hasVideoObjectLayer = false
        for index in payload.startIndex..<(payload.endIndex - 3) {
            guard payload[index] == 0, payload[index + 1] == 0, payload[index + 2] == 1 else { continue }
            let code = payload[index + 3]
            if code == 0xb6 { return false } // Coded pictures are not configuration.
            if (0x20...0x2f).contains(code) { hasVideoObjectLayer = true }
        }
        return hasVideoObjectLayer
    }
}
