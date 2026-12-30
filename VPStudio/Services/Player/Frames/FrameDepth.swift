import Accelerate
import CoreImage
import CoreML
import CoreVideo
import Foundation

/// Normalized inverse depth: 0.5 at the screen, larger values closer.
struct FrameDepth: Sendable {
    let size: FrameSize
    let values: [Float]
    let scene: [Float]

    init(size: FrameSize, values: [Float], scene: [Float]) throws {
        guard size.width > 0, size.height > 0, values.count == size.width * size.height,
              !scene.isEmpty else { throw FrameProcessingError.unavailable }
        self.size = size
        self.scene = scene
        let low = vDSP.minimum(values)
        let span = vDSP.maximum(values) - low
        guard low.isFinite, span.isFinite else { throw FrameProcessingError.unavailable }
        if span < 0.015 {
            self.values = Array(repeating: 0.5, count: values.count)
        } else {
            self.values = vDSP.multiply(1 / span, vDSP.add(-low, values))
        }
    }

    private init(smoothed: [Float], current: FrameDepth) {
        size = current.size
        scene = current.scene
        values = smoothed
    }

    func smoothed(after old: Self?) -> Self {
        guard let old, old.size == size, old.scene.count == scene.count else { return self }
        let difference = zip(scene, old.scene).reduce(Float.zero) { $0 + abs($1.0 - $1.1) }
        // No carried disparity across a hard cut, or on a featureless frame.
        guard difference / Float(scene.count) < 0.18, vDSP.maximum(values) > 0.5 else { return self }
        return Self(smoothed: vDSP.linearInterpolate(old.values, values, using: 0.45), current: self)
    }
}

/// The actor owns the model and its staging buffer. The caller admits one job at
/// most every 100 ms; loading and downsampling also happen away from the mirror.
actor FrameDepthEstimator: FrameDepthProviding {
    static let modelURL = Bundle.main.url(forResource: "DepthAnythingV2SmallF16", withExtension: "mlmodelc")
    private let url: URL?
    private var model: MLModel?
    private let width = 518, height = 392
    private lazy var context = CIContext(options: [.cacheIntermediates: false])
    private var input: CVPixelBuffer?

    init(url: URL? = FrameDepthEstimator.modelURL) { self.url = url }

    func estimate(_ picture: FramePicture) async throws -> FrameDepth {
        guard let url else { throw FrameProcessingError.unavailable }
        if model == nil { model = try await MLModel.load(contentsOf: url) }
        try Task.checkCancellation()
        if input == nil {
            let attributes = [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary] as CFDictionary
            guard CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, attributes, &input) == 0
            else { throw FrameProcessingError.unavailable }
        }
        guard let input, let model else { throw FrameProcessingError.unavailable }
        let image = CIImage(cvPixelBuffer: picture.buffer)
        let shrink = CGAffineTransform(scaleX: CGFloat(width) / image.extent.width,
                                       y: CGFloat(height) / image.extent.height)
        context.render(image.transformed(by: shrink), to: input)
        let scene = try signature(input)
        let features = try MLDictionaryFeatureProvider(dictionary: ["image": MLFeatureValue(pixelBuffer: input)])
        let result = try await model.prediction(from: features)
        try Task.checkCancellation()
        guard let map = result.featureValue(for: "depth")?.imageBufferValue,
              CVPixelBufferGetPixelFormatType(map) == kCVPixelFormatType_OneComponent16Half,
              FrameSize(map) == FrameSize(width, height),
              CVPixelBufferLockBaseAddress(map, .readOnly) == kCVReturnSuccess else {
            throw FrameProcessingError.unavailable
        }
        defer { CVPixelBufferUnlockBaseAddress(map, .readOnly) }
        var source = vImage_Buffer(data: CVPixelBufferGetBaseAddress(map), height: vImagePixelCount(height),
                                   width: vImagePixelCount(width), rowBytes: CVPixelBufferGetBytesPerRow(map))
        var values = [Float](repeating: 0, count: width * height)
        let status = values.withUnsafeMutableBytes { pixels in
            var output = vImage_Buffer(data: pixels.baseAddress, height: source.height, width: source.width,
                                       rowBytes: width * MemoryLayout<Float>.stride)
            return vImageConvert_Planar16FtoPlanarF(&source, &output, 0)
        }
        guard status == kvImageNoError else { throw FrameProcessingError.unavailable }
        return try FrameDepth(size: FrameSize(width, height), values: values, scene: scene)
    }

    private func signature(_ input: CVPixelBuffer) throws -> [Float] {
        guard CVPixelBufferLockBaseAddress(input, .readOnly) == kCVReturnSuccess else {
            throw FrameProcessingError.unavailable
        }
        defer { CVPixelBufferUnlockBaseAddress(input, .readOnly) }
        guard let pixels = CVPixelBufferGetBaseAddress(input)?.assumingMemoryBound(to: UInt8.self)
        else { throw FrameProcessingError.unavailable }
        var result: [Float] = []
        for y in stride(from: 16, to: height, by: 32) {
            for x in stride(from: 16, to: width, by: 32) {
                let index = y * CVPixelBufferGetBytesPerRow(input) + 4 * x
                for channel in 0..<3 { result.append(Float(pixels[index + channel]) / 255) }
            }
        }
        return result
    }
}
