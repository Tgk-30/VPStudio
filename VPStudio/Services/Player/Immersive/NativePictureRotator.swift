import CoreImage
import CoreVideo
import ImageIO

/// Turns decoded pictures upright for RealityKit screens, which ignore the
/// window layer's transform. Only rotated recordings (phone video) pay for it.
final class NativePictureRotator {
    private let context = CIContext(options: [.cacheIntermediates: false, .workingColorSpace: NSNull()])
    private var pool: CVPixelBufferPool?
    private var poolShape: (width: Int, height: Int, format: OSType)?

    /// Returns `buffer` turned `clockwise` degrees (0, 90, 180 or 270), or the
    /// buffer itself when no turn is needed. Colour attachments are carried over.
    func rotate(_ buffer: CVPixelBuffer, clockwise: Int) -> CVPixelBuffer? {
        let turn = ((clockwise % 360) + 360) % 360
        guard turn != 0 else { return buffer }
        let orientation: CGImagePropertyOrientation = turn == 90 ? .right : turn == 180 ? .down : .left
        var image = CIImage(cvPixelBuffer: buffer).oriented(orientation)
        image = image.transformed(by: CGAffineTransform(translationX: -image.extent.minX, y: -image.extent.minY))
        let width = Int(image.extent.width.rounded()), height = Int(image.extent.height.rounded())
        let format = CVPixelBufferGetPixelFormatType(buffer)
        guard width > 0, height > 0, let pool = pool(width: width, height: height, format: format) else { return nil }
        var output: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &output) == kCVReturnSuccess,
              let output else { return nil }
        // No colour management: keep the source values, including HDR ones.
        // A pooled surface can have the preceding picture's HDR metadata.
        // Supply the source's matrix to the YUV writer as well as the reader.
        CVBufferRemoveAllAttachments(output)
        CVBufferPropagateAttachments(buffer, output)
        context.render(image, to: output, bounds: CGRect(x: 0, y: 0, width: width, height: height), colorSpace: nil)
        CVBufferPropagateAttachments(buffer, output)
        return output
    }

    /// Swaps the two halves of a frame-packed 3D picture (left↔right for
    /// side-by-side, top↔bottom for over-under), for files that store the
    /// right eye first. RealityKit always takes the first view as the left eye.
    func swapEyes(_ buffer: CVPixelBuffer, sideBySide: Bool) -> CVPixelBuffer? {
        let width = CVPixelBufferGetWidth(buffer), height = CVPixelBufferGetHeight(buffer)
        let format = CVPixelBufferGetPixelFormatType(buffer)
        guard width > 1, height > 1, let pool = pool(width: width, height: height, format: format) else { return nil }
        let source = CIImage(cvPixelBuffer: buffer)
        let w = CGFloat(width), h = CGFloat(height)
        // Core Image's origin is bottom-left: the "top" half is y ≥ h/2.
        let first = sideBySide ? CGRect(x: 0, y: 0, width: w / 2, height: h) : CGRect(x: 0, y: h / 2, width: w, height: h / 2)
        let second = sideBySide ? CGRect(x: w / 2, y: 0, width: w / 2, height: h) : CGRect(x: 0, y: 0, width: w, height: h / 2)
        let shift = sideBySide ? CGAffineTransform(translationX: w / 2, y: 0) : CGAffineTransform(translationX: 0, y: -h / 2)
        let unshift = sideBySide ? CGAffineTransform(translationX: -w / 2, y: 0) : CGAffineTransform(translationX: 0, y: h / 2)
        let swapped = source.cropped(to: first).transformed(by: shift)
            .composited(over: source.cropped(to: second).transformed(by: unshift))
        var output: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &output) == kCVReturnSuccess,
              let output else { return nil }
        // A pooled surface can have the preceding picture's HDR metadata.
        // Supply the source's matrix to the YUV writer as well as the reader.
        CVBufferRemoveAllAttachments(output)
        CVBufferPropagateAttachments(buffer, output)
        context.render(swapped, to: output, bounds: CGRect(x: 0, y: 0, width: w, height: h), colorSpace: nil)
        CVBufferPropagateAttachments(buffer, output)
        return output
    }

    /// 2D of a packed 3D picture (J53): copies the first view (left, or top)
    /// over the second, so both eyes are shown the same whole picture. Run
    /// after `swapEyes`, so the first view is the left eye.
    func duplicateFirstEye(_ buffer: CVPixelBuffer, sideBySide: Bool) -> CVPixelBuffer? {
        let width = CVPixelBufferGetWidth(buffer), height = CVPixelBufferGetHeight(buffer)
        let format = CVPixelBufferGetPixelFormatType(buffer)
        guard width > 1, height > 1, let pool = pool(width: width, height: height, format: format) else { return nil }
        let source = CIImage(cvPixelBuffer: buffer)
        let w = CGFloat(width), h = CGFloat(height)
        // Core Image's origin is bottom-left: the "top" half is y ≥ h/2.
        let first = sideBySide ? CGRect(x: 0, y: 0, width: w / 2, height: h) : CGRect(x: 0, y: h / 2, width: w, height: h / 2)
        let toSecond = sideBySide ? CGAffineTransform(translationX: w / 2, y: 0) : CGAffineTransform(translationX: 0, y: -h / 2)
        let view = source.cropped(to: first)
        let doubled = view.transformed(by: toSecond).composited(over: view)
        var output: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &output) == kCVReturnSuccess,
              let output else { return nil }
        CVBufferRemoveAllAttachments(output)
        CVBufferPropagateAttachments(buffer, output)
        context.render(doubled, to: output, bounds: CGRect(x: 0, y: 0, width: w, height: h), colorSpace: nil)
        CVBufferPropagateAttachments(buffer, output)
        return output
    }

    private func pool(width: Int, height: Int, format: OSType) -> CVPixelBufferPool? {
        if let pool, let shape = poolShape, shape.width == width, shape.height == height, shape.format == format {
            return pool
        }
        let attributes: [CFString: Any] = [
            kCVPixelBufferWidthKey: width, kCVPixelBufferHeightKey: height,
            kCVPixelBufferPixelFormatTypeKey: format, kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary,
        ]
        var created: CVPixelBufferPool?
        guard CVPixelBufferPoolCreate(kCFAllocatorDefault, nil, attributes as CFDictionary, &created) == kCVReturnSuccess
        else { return nil }
        pool = created
        poolShape = (width, height, format)
        return created
    }
}
