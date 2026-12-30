import CoreGraphics
import CoreVideo
import IOSurface
import VideoToolbox

/// Keep the last picture alive so the buffer pool cannot recycle its identity.
/// A transient nil is not a frame, nor does it make the same picture new again.
struct DisplayedPictureProbe {
    private var previous: CVPixelBuffer?

    static func changed(from previous: CVPixelBuffer?, to picture: CVPixelBuffer?) -> Bool {
        guard let picture else { return false }
        guard let previous else { return true }
        guard picture !== previous else { return false }
        // The renderer can re-wrap the same displayed surface on each read.
        // Retaining the buffer keeps that surface out of the decoder pool.
        guard let old = CVPixelBufferGetIOSurface(previous)?.takeUnretainedValue(),
              let new = CVPixelBufferGetIOSurface(picture)?.takeUnretainedValue() else { return true }
        return IOSurfaceGetID(old) != IOSurfaceGetID(new)
    }

    /// Whether two pictures show the same pixels. Surface identity can't say:
    /// a fresh decode of one frame arrives on a new surface, and the renderer
    /// can show two different frames on one recycled surface. Both are drawn
    /// into tightly packed buffers, so row padding never counts.
    static func sameContent(_ first: CVPixelBuffer, _ second: CVPixelBuffer) -> Bool {
        if first === second { return true }
        let width = CVPixelBufferGetWidth(first), height = CVPixelBufferGetHeight(first)
        guard width > 0, height > 0, CVPixelBufferGetWidth(second) == width, CVPixelBufferGetHeight(second) == height,
              CVPixelBufferGetPixelFormatType(first) == CVPixelBufferGetPixelFormatType(second),
              let a = pixels(first, width: width, height: height), let b = pixels(second, width: width, height: height)
        else { return false }
        return a == b
    }

    private static func pixels(_ picture: CVPixelBuffer, width: Int, height: Int) -> [UInt8]? {
        var image: CGImage?
        guard VTCreateCGImageFromCVPixelBuffer(picture, options: nil, imageOut: &image) == noErr, let image,
              let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        var data = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = data.withUnsafeMutableBytes { raw -> Bool in
            guard let context = CGContext(data: raw.baseAddress, width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: width * 4, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        return drawn ? data : nil
    }

    mutating func poll(_ picture: CVPixelBuffer?) -> Bool {
        guard Self.changed(from: previous, to: picture) else { return false }
        previous = picture
        return true
    }

    mutating func reset(to picture: CVPixelBuffer? = nil) {
        previous = picture
    }
}
