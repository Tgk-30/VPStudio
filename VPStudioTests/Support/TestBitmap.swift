import CoreGraphics
import Foundation
import Testing

enum TestBitmap {
    // Compare every pixel, excluding PNG metadata and implementation-defined
    // padding at the end of the renderer’s scan lines.
    static func rgba(_ bitmap: CGImage) throws -> Data {
        let width = bitmap.width, height = bitmap.height
        var data = Data(count: width * height * 4)
        try data.withUnsafeMutableBytes { bytes in
            let context = try #require(CGContext(data: bytes.baseAddress, width: width, height: height,
                bitsPerComponent: 8, bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue))
            context.draw(bitmap, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        return data
    }
}
