import CoreGraphics
import Foundation
import Libavcodec
import Libavutil

/// One fragment worker's bitmap state. This is a separate video rendition:
/// no caption is baked into the original packet-copy session or its cache.
final class NativeBitmapVideoCompositor {
    enum Failure: Error { case unsupported, invalidWindow, limits, cancelled, unwritable }

    struct Source: Sendable {
        let timeline: NativeMatroskaCueCatalog.PGSTimeline
        let trackNumber: UInt64
    }

    // The first admitted conversion is tagged 8-bit 709 AVC. Do not reinterpret
    // untagged, wide-gamut, anamorphic or spatial video as this colour space.
    static func supports(_ parameters: AVCodecParameters, aspect: AVRational) -> Bool {
        parameters.codec_id == AV_CODEC_ID_H264 && parameters.codec_type == AVMEDIA_TYPE_VIDEO
            && [FF_PROFILE_H264_BASELINE, FF_PROFILE_H264_CONSTRAINED_BASELINE,
                FF_PROFILE_H264_MAIN, FF_PROFILE_H264_HIGH].contains(parameters.profile)
            && parameters.format == AV_PIX_FMT_YUV420P.rawValue && parameters.field_order == AV_FIELD_PROGRESSIVE
            && parameters.color_range == AVCOL_RANGE_MPEG && parameters.color_primaries == AVCOL_PRI_BT709
            && parameters.color_trc == AVCOL_TRC_BT709 && parameters.color_space == AVCOL_SPC_BT709
            && (2...1_920).contains(parameters.width) && (2...1_080).contains(parameters.height)
            && parameters.width % 2 == 0 && parameters.height % 2 == 0
            && aspect.num > 0 && aspect.num == aspect.den
    }

    private let source: Source
    private let reader: NativeMediaFileReader
    private var window: NativeMatroskaCueCatalog.PGSTimeline.Window?
    private var patch: Patch?

    init(source: Source, reader: NativeMediaFileReader) {
        self.source = source
        self.reader = reader
    }

    func apply(to frame: UnsafeMutablePointer<AVFrame>, at time: TimeInterval, isCancelled: () -> Bool) throws {
        guard !isCancelled() else { throw Failure.cancelled }
        guard let current = source.timeline.displayWindow(trackNumber: source.trackNumber, at: time)
        else { throw Failure.invalidWindow }
        if current != window {
            let decoded = try source.timeline.decode(current, from: reader)
            let next = try decoded.flatMap {
                try Patch($0, picture: CGSize(width: Int(frame.pointee.width), height: Int(frame.pointee.height)),
                          isCancelled: isCancelled)
            }
            patch = next
            window = current
        }
        if let patch { try patch.apply(to: frame, isCancelled: isCancelled) }
    }

    private struct Patch {
        private struct Luma { let alpha: UInt8; let y: UInt16 }
        private struct Chroma { var alpha: Int32 = 0; var u: Int32 = 0; var v: Int32 = 0 }
        private struct Rect {
            let x, y, width, height: Int
            var endX: Int { x + width }
            var endY: Int { y + height }
        }
        private static let maximumPixels = 1_048_576
        private let rect: Rect
        private let yPlane: [Luma]
        private let chroma: [Chroma]

        init?(_ display: NativePGSDisplaySet, picture: CGSize, isCancelled: () -> Bool) throws {
            guard !display.regions.isEmpty else { return nil }
            let pictureW = Int(picture.width), pictureH = Int(picture.height)
            let canvasW = Int(display.canvas.width), canvasH = Int(display.canvas.height)
            guard (2...1_920).contains(pictureW), (2...1_080).contains(pictureH),
                  pictureW % 2 == 0, pictureH % 2 == 0,
                  (1...8_192).contains(canvasW), (1...8_192).contains(canvasH) else { throw Failure.unsupported }

            func destination(_ image: CGImage, at origin: CGPoint) throws -> Rect {
                let x = Int(origin.x), y = Int(origin.y)
                guard x >= 0, y >= 0, image.width <= canvasW - x, image.height <= canvasH - y,
                      image.bitsPerComponent == 8, image.bitsPerPixel == 32,
                      image.bytesPerRow == image.width * 4,
                      image.alphaInfo == .premultipliedLast, image.bitmapInfo.contains(.byteOrder32Big)
                else { throw Failure.unsupported }
                let firstX = x * pictureW / canvasW, firstY = y * pictureH / canvasH
                let lastX = ((x + image.width) * pictureW + canvasW - 1) / canvasW
                let lastY = ((y + image.height) * pictureH + canvasH - 1) / canvasH
                return Rect(x: firstX, y: firstY, width: lastX - firstX, height: lastY - firstY)
            }
            let destinations = try display.regions.map { try destination($0.image, at: $0.origin) }
            // Round out to complete 4:2:0 samples, including the partially
            // covered chroma blocks on odd caption edges.
            let left = destinations.map(\.x).min()! & ~1, top = destinations.map(\.y).min()! & ~1
            let right = (destinations.map(\.endX).max()! + 1) & ~1, bottom = (destinations.map(\.endY).max()! + 1) & ~1
            let width = right - left, height = bottom - top, count = width * height
            guard count > 0, count <= Self.maximumPixels,
                  destinations.reduce(0, { $0 + $1.width * $1.height }) <= Self.maximumPixels * 2 else { throw Failure.limits }
            rect = Rect(x: left, y: top, width: width, height: height)
            var rgba: [UInt8] = Array(repeating: 0, count: count * 4)
            for (region, dst) in zip(display.regions, destinations) {
                guard !isCancelled() else { throw Failure.cancelled }
                let image = region.image, ox = Int(region.origin.x), oy = Int(region.origin.y)
                guard let data = image.dataProvider?.data, CFDataGetLength(data) == image.bytesPerRow * image.height,
                      let bytes = CFDataGetBytePtr(data) else { throw Failure.unsupported }
                for y in dst.y..<dst.endY {
                    if y.isMultiple(of: 16), isCancelled() { throw Failure.cancelled }
                    let sy = (2 * y + 1) * canvasH / (2 * pictureH) - oy
                    guard (0..<image.height).contains(sy) else { continue }
                    for x in dst.x..<dst.endX {
                        let sx = (2 * x + 1) * canvasW / (2 * pictureW) - ox
                        guard (0..<image.width).contains(sx) else { continue }
                        let read = sy * image.bytesPerRow + sx * 4
                        let opacity = Int(bytes[read + 3])
                        guard opacity > 0 else { continue }
                        let write = ((y - top) * width + x - left) * 4
                        for channel in 0..<4 {
                            let covered = Int(bytes[read + channel])
                            rgba[write + channel] = UInt8(min(255, covered + (Int(rgba[write + channel]) * (255 - opacity) + 127) / 255))
                        }
                    }
                }
            }
            var ys: [Luma] = []
            ys.reserveCapacity(count)
            var uv: [Chroma] = Array(repeating: Chroma(), count: count / 4)
            for y in 0..<height {
                if y.isMultiple(of: 16), isCancelled() { throw Failure.cancelled }
                for x in 0..<width {
                    let i = (y * width + x) * 4
                    let r = Int32(rgba[i]), g = Int32(rgba[i + 1]), b = Int32(rgba[i + 2]), a = Int32(rgba[i + 3])
                    // Limited-range Rec.709, with premultiplied colour and
                    // scaled alpha. Delay rounding until the destination mix.
                    ys.append(Luma(alpha: UInt8(a), y: UInt16(16 * a + 47 * r + 156 * g + 16 * b)))
                    let c = y / 2 * (width / 2) + x / 2
                    uv[c].alpha += a
                    uv[c].u += 128 * a - 26 * r - 86 * g + 112 * b
                    uv[c].v += 128 * a + 112 * r - 102 * g - 10 * b
                }
            }
            yPlane = ys
            chroma = uv
        }

        func apply(to frame: UnsafeMutablePointer<AVFrame>, isCancelled: () -> Bool) throws {
            let guarded = frame.pointee
            guard guarded.format == AV_PIX_FMT_YUV420P.rawValue,
                  rect.endX <= guarded.width, rect.endY <= guarded.height,
                  guarded.linesize.0 >= guarded.width, guarded.linesize.1 >= guarded.width / 2,
                  guarded.linesize.2 >= guarded.width / 2, av_frame_make_writable(frame) >= 0,
                  let y = frame.pointee.data.0, let u = frame.pointee.data.1, let v = frame.pointee.data.2
            else { throw Failure.unwritable }
            for j in 0..<rect.height {
                if j.isMultiple(of: 16), isCancelled() { throw Failure.cancelled }
                let start = (rect.y + j) * Int(frame.pointee.linesize.0) + rect.x
                for i in 0..<rect.width {
                    let pixel = yPlane[j * rect.width + i]
                    if pixel.alpha == 0 { continue }
                    let dst = start + i
                    y[dst] = UInt8((Int(pixel.y) + Int(y[dst]) * (255 - Int(pixel.alpha)) + 127) / 255)
                }
            }
            for j in 0..<(rect.height / 2) {
                if j.isMultiple(of: 16), isCancelled() { throw Failure.cancelled }
                let row = rect.y / 2 + j, col = rect.x / 2
                let startU = row * Int(frame.pointee.linesize.1) + col, startV = row * Int(frame.pointee.linesize.2) + col
                for i in 0..<(rect.width / 2) {
                    let pixel = chroma[j * (rect.width / 2) + i]
                    if pixel.alpha == 0 { continue }
                    let transparent = 1_020 - pixel.alpha
                    u[startU + i] = UInt8((pixel.u + Int32(u[startU + i]) * transparent + 510) / 1_020)
                    v[startV + i] = UInt8((pixel.v + Int32(v[startV + i]) * transparent + 510) / 1_020)
                }
            }
        }
    }
}
