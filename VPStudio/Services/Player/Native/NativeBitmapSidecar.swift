import Foundation
import Libavcodec
import Libavformat
import Libavutil

/// Only bytes the viewer selected. Never give a demuxer an index URL,
/// construct a sibling URL or follow a path from an index.
enum NativeBitmapSidecar {
    private typealias Failure = ExternalSubtitlePreparationError
    private static let maximumPixels = 32 * 1_024 * 1_024

    static func decode(_ data: Data) throws -> [VPSubtitlePart] {
        guard !Thread.isMainThread, data.count <= SubtitleParser.maximumInputBytes else { throw Failure.tooLarge }
        let (index, bytes) = try NativeVobSubIndex.unpack(data)
        let pgs = bytes.starts(with: [0x50, 0x47])
        guard pgs || bytes.starts(with: [0, 0, 1, 0xBA]) else { throw Failure.unsupportedFormat }
        guard let format = avformat_alloc_context() else { throw Failure.unavailableFile }
        defer { avformat_free_context(format) }
        guard let stream = avformat_new_stream(format, nil), let par = stream.pointee.codecpar else {
            throw Failure.unavailableFile
        }
        stream.pointee.time_base = AVRational(num: 1, den: 90_000)
        par.pointee.codec_type = AVMEDIA_TYPE_SUBTITLE
        par.pointee.codec_id = pgs ? AV_CODEC_ID_HDMV_PGS_SUBTITLE : AV_CODEC_ID_DVD_SUBTITLE
        if !pgs {
            par.pointee.width = Int32(index?.size.width ?? 720)
            par.pointee.height = Int32(index?.size.height ?? 576)
            if let palette = index?.palette {
                let extra = Data("palette: \(palette)\n".utf8)
                guard let memory = av_mallocz(extra.count + Int(AV_INPUT_BUFFER_PADDING_SIZE)) else { throw Failure.tooLarge }
                par.pointee.extradata = memory.assumingMemoryBound(to: UInt8.self)
                par.pointee.extradata_size = Int32(extra.count)
                extra.copyBytes(to: par.pointee.extradata, count: extra.count)
            }
        }
        var owned = av_packet_alloc()
        defer { av_packet_free(&owned) }
        guard let packet = owned, let decoder = NativeEngineSubtitleDecoder(stream: stream, bitmapPixelLimit: maximumPixels)
        else { throw Failure.unsupportedFormat }

        var count = 0
        func submit(_ payload: [UInt8], _ pts: Int64) throws {
            try Task.checkCancellation()
            count += 1
            guard count <= SubtitleParser.maximumCueCount * 2, !payload.isEmpty,
                  payload.count <= NativePGSDisplaySet.maximumEncodedBytes,
                  av_new_packet(packet, Int32(payload.count)) >= 0 else { throw Failure.tooLarge }
            defer { av_packet_unref(packet) }
            payload.withUnsafeBytes { packet.pointee.data.update(from: $0.bindMemory(to: UInt8.self).baseAddress!, count: payload.count) }
            packet.pointee.pts = pts
            decoder.decode(packet)
            if decoder.exceededBitmapBudget { throw Failure.tooLarge }
        }

        if pgs { try presentationGraphics(bytes, submit: submit) }
        else { try dvd(bytes, index: index, submit: submit) }
        let parts = decoder.track.bitmapParts()
        guard !parts.isEmpty else { throw Failure.noVisibleCues }
        return parts
    }

    /// Each SUP segment has a PG, 90 kHz PTS/DTS header. Decode a whole
    /// display set, including empty compositions, at the PCS time.
    private static func presentationGraphics(_ b: [UInt8], submit: ([UInt8], Int64) throws -> Void) throws {
        var i = 0, pts: Int64?
        var packet = [UInt8]()
        var segments = 0
        while i < b.count {
            try Task.checkCancellation()
            guard b.count - i >= 13, b[i] == 0x50, b[i + 1] == 0x47 else { throw Failure.noVisibleCues }
            let type = b[i + 10]
            let size = Int(b[i + 11]) << 8 | Int(b[i + 12])
            let next = i + 13 + size
            guard next <= b.count, [0x14, 0x15, 0x16, 0x17, 0x80].contains(type) else { throw Failure.noVisibleCues }
            segments += 1
            guard segments <= 128, packet.count + size + 3 <= NativePGSDisplaySet.maximumEncodedBytes else {
                throw Failure.tooLarge
            }
            if type == 0x16 {
                guard packet.isEmpty, size >= 11 else { throw Failure.noVisibleCues }
                pts = b[(i + 2)..<(i + 6)].reduce(Int64(0)) { $0 << 8 | Int64($1) }
            }
            guard let time = pts else { throw Failure.noVisibleCues }
            packet += b[(i + 10)..<next]
            if type == 0x80 {
                guard size == 0 else { throw Failure.noVisibleCues }
                try submit(packet, time)
                packet.removeAll(keepingCapacity: true)
                pts = nil
                segments = 0
            }
            i = next
        }
        guard packet.isEmpty else { throw Failure.noVisibleCues }
    }

    /// MPEG-2 program-stream packs, private_stream_1, DVD subpicture IDs
    /// 0x20...0x3f. A single subpicture can span multiple sectors.
    private static func dvd(_ b: [UInt8], index: NativeVobSubIndex?, submit: ([UInt8], Int64) throws -> Void) throws {
        func word(_ i: Int) -> Int { Int(b[i]) << 8 | Int(b[i + 1]) }
        var selected = index?.stream
        var i = 0, packStart = 0, matched = 0
        var pts: Int64?
        var picture = [UInt8]()
        while i < b.count {
            try Task.checkCancellation()
            guard b.count - i >= 4, word(i) == 0, b[i + 2] == 1 else { throw Failure.noVisibleCues }
            let id = b[i + 3]
            if id == 0xB9 { break }
            if id == 0xBA {
                guard b.count - i >= 14, b[i + 4] & 0xC0 == 0x40 else { throw Failure.noVisibleCues }
                packStart = i
                i += 14 + Int(b[i + 13] & 7)
                guard i <= b.count else { throw Failure.noVisibleCues }
                continue
            }
            guard b.count - i >= 6 else { throw Failure.noVisibleCues }
            let end = i + 6 + word(i + 4)
            guard end <= b.count else { throw Failure.noVisibleCues }
            defer { i = end }
            if id == 0xBE || id == 0xBB { continue } // padding or system header
            guard id == 0xBD, end - i >= 10, b[i + 6] & 0xC0 == 0x80 else { throw Failure.noVisibleCues }
            let p = i + 9 + Int(b[i + 8])
            guard p < end, (0x20...0x3F).contains(b[p]) else { throw Failure.noVisibleCues }
            if selected == nil { selected = b[p] }
            guard selected == b[p] else { continue }
            if picture.isEmpty, let index {
                guard let time = index.timestamps[packStart] else { throw Failure.invalidPair }
                matched += 1
                pts = time
            } else if picture.isEmpty {
                guard b[i + 7] & 0x80 != 0, b[i + 8] >= 5,
                      b[i + 9] & 1 == 1, b[i + 11] & 1 == 1, b[i + 13] & 1 == 1 else { throw Failure.noVisibleCues }
                let high = Int64((b[i + 9] >> 1) & 7) << 30
                pts = high | Int64(word(i + 10) >> 1) << 15 | Int64(word(i + 12) >> 1)
            }
            picture += b[(p + 1)..<end]
            guard picture.count >= 2, let time = pts else { throw Failure.noVisibleCues }
            let size = Int(picture[0]) << 8 | Int(picture[1])
            guard size >= 4, picture.count <= size else { throw Failure.noVisibleCues }
            if size == picture.count {
                try submit(picture, time)
                picture.removeAll(keepingCapacity: true)
                pts = nil
            }
        }
        guard picture.isEmpty else { throw Failure.noVisibleCues }
        if let index, matched != index.timestamps.count { throw Failure.invalidPair }
    }
}
