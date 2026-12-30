#if os(visionOS)
import UIKit

/// The layers of a mounted window, drawn into a picture a test can read. The test simulator gives
/// `drawHierarchy` an empty dark image, and a check that reads it passes without seeing anything
/// (T11, 2026-12-23). A picture with nothing in it is nil here, so `try #require` stops the test.
/// The system's glass and materials are not in it: they are made outside the app.
@MainActor
struct WindowPicture {
    private let bytes: [UInt8]
    private let width: Int
    private let height: Int

    init?(_ view: UIView) {
        let width = Int(view.bounds.width), height = Int(view.bounds.height)
        guard width > 0, height > 0 else { return nil }
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = bytes.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.translateBy(x: 0, y: CGFloat(height))
            context.scaleBy(x: 1, y: -1)
            view.layer.render(in: context)
            return true
        }
        let first = Array(bytes.prefix(4))
        guard drawn, stride(from: 0, to: bytes.count, by: 4).contains(where: { Array(bytes[$0..<$0 + 4]) != first }) else { return nil }
        self.bytes = bytes
        self.width = width
        self.height = height
    }

    /// 0 for black or nothing, 1 for white. Nil outside the picture.
    func brightness(at point: CGPoint) -> CGFloat? {
        let x = Int(point.x.rounded(.down)), y = Int(point.y.rounded(.down))
        guard (0..<width).contains(x), (0..<height).contains(y) else { return nil }
        let i = (y * width + x) * 4
        return (CGFloat(bytes[i]) + CGFloat(bytes[i + 1]) + CGFloat(bytes[i + 2])) / (3 * 255)
    }
}
#endif
