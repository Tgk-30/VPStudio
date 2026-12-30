import Foundation
import Libavcodec
import Libavformat
import Libavutil

/// Authored static HDR metadata from the source container/initial decoded
/// picture, retained in every native initialization. Later changes cannot
/// silently reuse the first movie's metadata.
struct NativeVideoHDRMetadata: Equatable, Sendable {
    enum Failure: Error {
        case invalidMetadata, changedMetadata, allocation
        case frameMetadataChanged(mastering: Bool, source: [Double], frame: [Double])
    }
    let mastering: Data?
    let light: Data?

    init(stream: UnsafeMutablePointer<AVStream>) throws {
        func read(_ type: AVPacketSideDataType, size: Int) throws -> Data? {
            guard let parameters = stream.pointee.codecpar,
                  stream.pointee.nb_side_data >= 0, stream.pointee.nb_side_data <= 64,
                  stream.pointee.nb_side_data == 0 || stream.pointee.side_data != nil,
                  parameters.pointee.nb_coded_side_data >= 0, parameters.pointee.nb_coded_side_data <= 64,
                  parameters.pointee.nb_coded_side_data == 0 || parameters.pointee.coded_side_data != nil else { throw Failure.invalidMetadata }
            guard (0..<Int(stream.pointee.nb_side_data)).filter({ stream.pointee.side_data![$0].type == type }).count <= 1 else {
                throw Failure.invalidMetadata
            }
            var legacySize = 0
            let legacyPointer = av_stream_get_side_data(stream, type, &legacySize)
            guard legacyPointer == nil || legacySize == size else { throw Failure.invalidMetadata }
            let legacy = legacyPointer.map { Data(bytes: $0, count: legacySize) }
            let matches = (0..<Int(parameters.pointee.nb_coded_side_data)).filter { parameters.pointee.coded_side_data![$0].type == type }
            guard matches.count <= 1 else { throw Failure.invalidMetadata }
            let coded: Data?
            if let index = matches.first {
                let side = parameters.pointee.coded_side_data![index]
                guard side.size == size, let bytes = side.data else { throw Failure.invalidMetadata }
                coded = Data(bytes: bytes, count: size)
            } else { coded = nil }
            if let legacy, let coded, !Self.equivalent(legacy, coded, mastering: type == AV_PKT_DATA_MASTERING_DISPLAY_METADATA) {
                throw Failure.changedMetadata
            }
            return coded ?? legacy
        }
        mastering = try read(AV_PKT_DATA_MASTERING_DISPLAY_METADATA, size: MemoryLayout<AVMasteringDisplayMetadata>.size)
        light = try read(AV_PKT_DATA_CONTENT_LIGHT_LEVEL, size: MemoryLayout<AVContentLightMetadata>.size)
        if let mastering, !Self.equivalent(mastering, mastering, mastering: true) { throw Failure.invalidMetadata }
        if let light, !Self.equivalent(light, light, mastering: false) { throw Failure.invalidMetadata }

    }

    private init(mastering: Data?, light: Data?) throws {
        if let mastering {
            guard mastering.count == MemoryLayout<AVMasteringDisplayMetadata>.size,
                  Self.equivalent(mastering, mastering, mastering: true) else { throw Failure.invalidMetadata }
        }
        if let light {
            guard light.count == MemoryLayout<AVContentLightMetadata>.size,
                  Self.equivalent(light, light, mastering: false) else { throw Failure.invalidMetadata }
        }
        self.mastering = mastering; self.light = light
    }

    /// The first decoded source picture is also authored authority. Matroska
    /// need not repeat HEVC's static SEI in container side data. Freeze missing
    /// fields here, before encoding; never replace contradictory container data.
    func adoptingInitialFrameMetadata(_ frame: UnsafeMutablePointer<AVFrame>) throws -> Self {
        func read(_ kind: AVFrameSideDataType, size: Int) throws -> Data? {
            guard let side = av_frame_get_side_data(frame, kind) else { return nil }
            guard side.pointee.size == size, let bytes = side.pointee.data else { throw Failure.invalidMetadata }
            return Data(bytes: bytes, count: size)
        }
        let frameMastering = try read(AV_FRAME_DATA_MASTERING_DISPLAY_METADATA, size: MemoryLayout<AVMasteringDisplayMetadata>.size)
        let frameLight = try read(AV_FRAME_DATA_CONTENT_LIGHT_LEVEL, size: MemoryLayout<AVContentLightMetadata>.size)
        let result = try Self(mastering: mastering ?? frameMastering, light: light ?? frameLight)
        try result.validate(frame: frame)
        return result
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        for (a, b, isMastering) in [(lhs.mastering, rhs.mastering, true), (lhs.light, rhs.light, false)] {
            if a == nil && b == nil { continue }
            guard let a, let b, equivalent(a, b, mastering: isMastering) else { return false }
        }
        return true
    }

    func validate(frame: UnsafeMutablePointer<AVFrame>) throws {
        for (kind, expected, isMastering) in [(AV_FRAME_DATA_MASTERING_DISPLAY_METADATA, mastering, true),
                                            (AV_FRAME_DATA_CONTENT_LIGHT_LEVEL, light, false)] {
            guard let side = av_frame_get_side_data(frame, kind) else { continue }
            guard let expected, side.pointee.size == expected.count, let data = side.pointee.data else { throw Failure.changedMetadata }
            let actual = Data(bytes: data, count: expected.count)
            guard Self.equivalent(expected, actual, mastering: isMastering) else {
                throw Failure.frameMetadataChanged(mastering: isMastering,
                    source: Self.values(expected, mastering: isMastering), frame: Self.values(actual, mastering: isMastering))
            }
        }
    }

    func apply(to parameters: UnsafeMutablePointer<AVCodecParameters>) throws {
        for (kind, value) in [(AV_PKT_DATA_MASTERING_DISPLAY_METADATA, mastering), (AV_PKT_DATA_CONTENT_LIGHT_LEVEL, light)] {
            guard let value else { continue }
            guard let side = av_packet_side_data_new(&parameters.pointee.coded_side_data,
                &parameters.pointee.nb_coded_side_data, kind, value.count, 0) else { throw Failure.allocation }
            value.withUnsafeBytes { side.pointee.data.update(from: $0.bindMemory(to: UInt8.self).baseAddress!, count: value.count) }
        }
    }

    private static func values(_ data: Data, mastering: Bool) -> [Double] {
        if !mastering {
            let value = data.withUnsafeBytes { $0.loadUnaligned(as: AVContentLightMetadata.self) }
            return [Double(value.MaxCLL), Double(value.MaxFALL)]
        }
        let a = data.withUnsafeBytes { $0.loadUnaligned(as: AVMasteringDisplayMetadata.self) }
        let values = [a.display_primaries.0.0, a.display_primaries.0.1, a.display_primaries.1.0, a.display_primaries.1.1,
                      a.display_primaries.2.0, a.display_primaries.2.1, a.white_point.0, a.white_point.1, a.min_luminance, a.max_luminance]
        return [Double(a.has_primaries), Double(a.has_luminance)] + values.map { $0.den > 0 ? Double($0.num) / Double($0.den) : .nan }
    }

    private static func equivalent(_ first: Data, _ second: Data, mastering: Bool) -> Bool {
        if !mastering {
            guard first.count == MemoryLayout<AVContentLightMetadata>.size, second.count == first.count else { return false }
            let a = first.withUnsafeBytes { $0.loadUnaligned(as: AVContentLightMetadata.self) }
            let b = second.withUnsafeBytes { $0.loadUnaligned(as: AVContentLightMetadata.self) }
            return a.MaxCLL <= 65_535 && a.MaxFALL <= 65_535 && a.MaxCLL == b.MaxCLL && a.MaxFALL == b.MaxFALL
        }
        guard first.count == MemoryLayout<AVMasteringDisplayMetadata>.size, second.count == first.count else { return false }
        let a = first.withUnsafeBytes { $0.loadUnaligned(as: AVMasteringDisplayMetadata.self) }
        let b = second.withUnsafeBytes { $0.loadUnaligned(as: AVMasteringDisplayMetadata.self) }
        guard [0, 1].contains(a.has_primaries), [0, 1].contains(a.has_luminance),
              a.has_primaries == b.has_primaries, a.has_luminance == b.has_luminance else { return false }
        var pairs: [(AVRational, AVRational)] = []
        if a.has_primaries == 1 {
            pairs += [(a.display_primaries.0.0, b.display_primaries.0.0), (a.display_primaries.0.1, b.display_primaries.0.1),
                      (a.display_primaries.1.0, b.display_primaries.1.0), (a.display_primaries.1.1, b.display_primaries.1.1),
                      (a.display_primaries.2.0, b.display_primaries.2.0), (a.display_primaries.2.1, b.display_primaries.2.1),
                      (a.white_point.0, b.white_point.0), (a.white_point.1, b.white_point.1)]
        }
        if a.has_luminance == 1 { pairs += [(a.min_luminance, b.min_luminance), (a.max_luminance, b.max_luminance)] }
        return pairs.allSatisfy { x, y in x.den > 0 && y.den > 0 && x.num >= 0 && y.num >= 0
            && abs(Double(x.num) / Double(x.den) - Double(y.num) / Double(y.den)) <= 1e-8 }
    }
}
