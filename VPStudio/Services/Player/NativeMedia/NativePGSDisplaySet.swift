import CoreGraphics
import Foundation
import Libavcodec
import Libavutil

/// One independently decodable Blu-ray display set from a Matroska block.
/// Never reuse palette/object state from a previous seek or language.
struct NativePGSDisplaySet: Sendable {
    enum Failure: Error, Equatable { case malformed, dependentDisplay, limitExceeded, decoderUnavailable }

    struct Region: Sendable {
        let origin: CGPoint
        let image: CGImage
        let isForced: Bool
    }

    let canvas: CGSize
    /// An authored empty composition, not a decoder error, clears the picture.
    let regions: [Region]
    static let maximumEncodedBytes = 2 * 1_024 * 1_024
    private static let maximumPixels = 4 * 1_024 * 1_024

    private struct Placement {
        let id, window, x, y: Int
        let forced: Bool
    }

    private struct Object {
        let width, height: Int
        var remaining: Int
    }

    /// Constrain encoded lengths and allocation dimensions *before* FFmpeg.
    /// Fully stateful/cropped display sets are not guessed at from an index.
    init(decoding packet: Data) throws {
        guard !Thread.isMainThread else { throw Failure.decoderUnavailable }
        guard packet.count <= Self.maximumEncodedBytes else { throw Failure.limitExceeded }
        func byte(_ i: Int) -> Int { Int(packet[packet.startIndex + i]) }
        func uint16(_ i: Int) -> Int { byte(i) << 8 | byte(i + 1) }
        func uint24(_ i: Int) -> Int { uint16(i) << 8 | byte(i + 2) }

        var cursor = 0, segments = 0, width = 0, height = 0, paletteID = 0
        var epochStart = false, ended = false, sawPalette = false
        var placements: [Placement] = []
        var windows: [Int: CGRect] = [:]
        var objects: [Int: Object] = [:]
        var pixels = 0
        while cursor < packet.count {
            guard !ended, packet.count - cursor >= 3 else { throw Failure.malformed }
            segments += 1
            guard segments <= 128 else { throw Failure.limitExceeded }
            let kind = byte(cursor), size = uint16(cursor + 1)
            let p = cursor + 3
            guard size <= packet.count - p else { throw Failure.malformed }
            cursor = p + size
            switch kind {
            case 0x16: // Presentation composition
                guard segments == 1, size >= 11 else { throw Failure.malformed }
                width = uint16(p)
                height = uint16(p + 2)
                guard (1...4096).contains(width), (1...2160).contains(height) else { throw Failure.limitExceeded }
                epochStart = byte(p + 7) == 0x80
                paletteID = byte(p + 9)
                let count = byte(p + 10)
                guard count <= 2 else { throw Failure.limitExceeded }
                guard size == 11 + count * 8, count == 0 || epochStart else { throw Failure.dependentDisplay }
                for i in 0..<count {
                    let offset = p + 11 + i * 8
                    let flags = byte(offset + 3)
                    guard flags & ~0x40 == 0 else { throw Failure.dependentDisplay }
                    placements.append(.init(id: uint16(offset), window: byte(offset + 2),
                        x: uint16(offset + 4), y: uint16(offset + 6), forced: flags != 0))
                }
            case 0x17: // Author's window geometry
                guard width > 0, size >= 1, windows.isEmpty else { throw Failure.malformed }
                let count = byte(p)
                guard (1...2).contains(count), size == 1 + count * 9 else { throw Failure.malformed }
                for i in 0..<count {
                    let o = p + 1 + i * 9, id = byte(o)
                    let x = uint16(o + 1), y = uint16(o + 3), w = uint16(o + 5), h = uint16(o + 7)
                    guard windows[id] == nil, w > 0, h > 0, x + w <= width, y + h <= height else { throw Failure.malformed }
                    windows[id] = CGRect(x: x, y: y, width: w, height: h)
                }
            case 0x14: // Palette
                guard width > 0, !sawPalette, (7...1282).contains(size),
                      (size - 2).isMultiple(of: 5), byte(p) == paletteID else { throw Failure.malformed }
                var colors = Set<Int>()
                for i in stride(from: p + 2, to: cursor, by: 5) {
                    guard colors.insert(byte(i)).inserted else { throw Failure.malformed }
                }
                sawPalette = true
            case 0x15: // Run-length encoded object, possibly split across segments
                guard epochStart, size > 4 else { throw Failure.dependentDisplay }
                let id = uint16(p), flags = byte(p + 3)
                guard placements.contains(where: { $0.id == id }), flags & 0x3f == 0 else { throw Failure.malformed }
                let first = flags & 0x80 != 0, last = flags & 0x40 != 0
                let consumed: Int
                if first {
                    guard size > 11, objects[id] == nil else { throw Failure.malformed }
                    let total = uint24(p + 4) - 4, w = uint16(p + 7), h = uint16(p + 9)
                    guard total > 0, total <= Self.maximumEncodedBytes,
                          (1...width).contains(w), (1...height).contains(h), w * h <= Self.maximumPixels - pixels
                    else { throw Failure.limitExceeded }
                    pixels += w * h
                    objects[id] = Object(width: w, height: h, remaining: total)
                    consumed = size - 11
                } else {
                    consumed = size - 4
                }
                guard var object = objects[id], object.remaining >= consumed else { throw Failure.malformed }
                object.remaining -= consumed
                guard last == (object.remaining == 0) else { throw Failure.malformed }
                objects[id] = object
            case 0x80:
                guard size == 0, width > 0 else { throw Failure.malformed }
                ended = true
            default:
                throw Failure.dependentDisplay
            }
        }
        guard ended else { throw Failure.malformed }
        self.canvas = CGSize(width: width, height: height)
        if placements.isEmpty {
            regions = []
            return
        }
        guard sawPalette, !windows.isEmpty else { throw Failure.dependentDisplay }
        var renderPixels = 0
        for place in placements {
            guard let object = objects[place.id], object.remaining == 0, let window = windows[place.window],
                  window.contains(CGRect(x: place.x, y: place.y, width: object.width, height: object.height))
            else { throw Failure.dependentDisplay }
            renderPixels += object.width * object.height
        }
        guard renderPixels <= Self.maximumPixels else { throw Failure.limitExceeded }
        regions = try Self.render(packet, placements: placements, objects: objects)
    }

    private static func render(_ encoded: Data, placements: [Placement], objects: [Int: Object]) throws -> [Region] {
        guard let codec = avcodec_find_decoder(AV_CODEC_ID_HDMV_PGS_SUBTITLE),
              let context = avcodec_alloc_context3(codec) else { throw Failure.decoderUnavailable }
        var contextToFree: UnsafeMutablePointer<AVCodecContext>? = context
        defer { avcodec_free_context(&contextToFree) }
        context.pointee.err_recognition = AV_EF_EXPLODE
        guard avcodec_open2(context, codec, nil) >= 0, let packet = av_packet_alloc() else { throw Failure.decoderUnavailable }
        var packetToFree: UnsafeMutablePointer<AVPacket>? = packet
        defer { av_packet_free(&packetToFree) }
        guard av_new_packet(packet, Int32(encoded.count)) >= 0, let buffer = packet.pointee.data else { throw Failure.decoderUnavailable }
        encoded.copyBytes(to: buffer, count: encoded.count)
        var output = AVSubtitle()
        defer { avsubtitle_free(&output) }
        var got: Int32 = 0
        guard avcodec_decode_subtitle2(context, &output, &got, packet) == encoded.count,
              got != 0, output.num_rects == placements.count, let rects = output.rects else { throw Failure.malformed }

        return try placements.enumerated().map { index, place in
            guard let rect = rects[index]?.pointee, let object = objects[place.id], rect.type == SUBTITLE_BITMAP,
                  rect.x == place.x, rect.y == place.y, rect.w == object.width, rect.h == object.height,
                  (1...256).contains(rect.nb_colors), rect.linesize.0 == rect.w,
                  let indices = rect.data.0, let palette = rect.data.1 else { throw Failure.malformed }
            let colors = (0..<Int(rect.nb_colors)).map { i -> (UInt8, UInt8, UInt8, UInt8) in
                let argb = UnsafeRawPointer(palette).loadUnaligned(fromByteOffset: i * 4, as: UInt32.self)
                let alpha = argb >> 24
                func component(_ shift: UInt32) -> UInt8 { UInt8((((argb >> shift) & 255) * alpha + 127) / 255) }
                return (component(16), component(8), component(0), UInt8(alpha))
            }
            let count = object.width * object.height
            var rgba = Data(count: count * 4)
            try rgba.withUnsafeMutableBytes { raw in
                let bytes = raw.bindMemory(to: UInt8.self)
                for i in 0..<count {
                    let color = Int(indices[i])
                    guard colors.indices.contains(color) else { throw Failure.malformed }
                    let (r, g, b, a) = colors[color]
                    bytes[i * 4] = r
                    bytes[i * 4 + 1] = g
                    bytes[i * 4 + 2] = b
                    bytes[i * 4 + 3] = a
                }
            }
            guard let provider = CGDataProvider(data: rgba as CFData),
                  let image = CGImage(width: object.width, height: object.height, bitsPerComponent: 8,
                      bitsPerPixel: 32, bytesPerRow: object.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                      bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue).union(.byteOrder32Big),
                      provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
            else { throw Failure.decoderUnavailable }
            return Region(origin: CGPoint(x: place.x, y: place.y), image: image, isForced: place.forced)
        }
    }
}
