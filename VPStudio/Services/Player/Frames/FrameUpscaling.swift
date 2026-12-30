import CoreMedia
import CoreVideo
import Foundation
import VideoToolbox

struct FrameUpscaling: Sendable {
    let target: FrameSize
    let scaler: any FrameScaling

    static func plan(for signal: FrameSignal, window: FrameSize) throws -> Self {
        #if targetEnvironment(simulator)
        throw FrameProcessingError.simulator
        #else
        typealias Config = VTLowLatencySuperResolutionScalerConfiguration
        guard Config.isSupported else { throw FrameProcessingError.unsupported }
        let size = signal.size
        guard let lower = Config.minimumDimensions, let upper = Config.maximumDimensions,
              size.width >= lower.width, size.height >= lower.height,
              size.width <= upper.width, size.height <= upper.height else { throw FrameProcessingError.size }
        let factors = Config.supportedScaleFactors(frameWidth: size.width, frameHeight: size.height)
        let factor = try scaleFactor(source: size, window: window, supported: factors)
        let config = Config(frameWidth: size.width, frameHeight: size.height, scaleFactor: factor)
        let source = config.sourcePixelBufferAttributes
        let destination = config.destinationPixelBufferAttributes
        guard signal.format != kCVPixelFormatType_32BGRA, config.supportedPixelFormats.contains(signal.format),
              source[kCVPixelBufferPixelFormatTypeKey as String] as? OSType == signal.format,
              destination[kCVPixelBufferPixelFormatTypeKey as String] as? OSType == signal.format,
              source[kCVPixelBufferWidthKey as String] as? Int == size.width,
              source[kCVPixelBufferHeightKey as String] as? Int == size.height,
              let width = destination[kCVPixelBufferWidthKey as String] as? Int,
              let height = destination[kCVPixelBufferHeightKey as String] as? Int,
              width > size.width, height > size.height else { throw FrameProcessingError.signal }
        return Self(target: FrameSize(width, height), scaler: FrameSystemScaler(config))
        #endif
    }

    static func scaleFactor(source: FrameSize, window: FrameSize, supported: [Float]) throws -> Float {
        guard source.width > 0, source.height > 0, window.width > source.width, window.height > source.height
        else { throw FrameProcessingError.smallWindow }
        let needed = min(Float(window.width) / Float(source.width), Float(window.height) / Float(source.height))
        let factors = supported.filter { $0.isFinite && $0 > 1 }.sorted()
        guard let factor = factors.first(where: { $0 >= needed }) ?? factors.last else { throw FrameProcessingError.size }
        return factor
    }

    /// Never return a differently formatted image or a sample carrying the processor's defaults.
    func process(_ picture: FramePicture) async throws -> FramePicture {
        let source = FrameSize(picture.buffer)
        guard target.width > source.width, target.height > source.height else { throw FrameProcessingError.size }
        let output = try await scaler.scale(picture, target: target)
        guard output.buffer !== picture.buffer, FrameSize(output.buffer) == target,
              CVPixelBufferGetPixelFormatType(output.buffer) == CVPixelBufferGetPixelFormatType(picture.buffer)
        else { throw FrameProcessingError.signal }
        FrameSignal.copyAttachments(from: picture.buffer, to: output.buffer)
        return FramePicture(buffer: output.buffer, time: picture.time)
    }
}

#if !targetEnvironment(simulator)
private actor FrameSystemScaler: FrameScaling {
    private let configuration: VTLowLatencySuperResolutionScalerConfiguration
    private var session: Session?

    init(_ config: VTLowLatencySuperResolutionScalerConfiguration) {
        configuration = config
    }

    func scale(_ picture: FramePicture, target: FrameSize) async throws -> FramePicture {
        if session == nil { session = try Session(configuration) }
        try Task.checkCancellation()
        guard let session else { throw FrameProcessingError.failed }
        return try await session.process(picture)
    }

    /// Session creation can load a model. Its lifetime spans the last completion,
    /// including a cancelled call: never end a session while it owns a surface.
    private final class Session {
        let processor = VTFrameProcessor()
        let input: FramePool
        let output: FramePool

        init(_ config: VTLowLatencySuperResolutionScalerConfiguration) throws {
            input = try FramePool(config.sourcePixelBufferAttributes)
            output = try FramePool(config.destinationPixelBufferAttributes)
            try processor.startSession(configuration: config)
        }

        deinit { processor.endSession() }

        func process(_ picture: FramePicture) async throws -> FramePicture {
            let source = try input.take()
            let destination = try output.take()
            try copyPlanes(picture.buffer, to: source)
            FrameSignal.copyAttachments(from: picture.buffer, to: source)
            FrameSignal.copyAttachments(from: picture.buffer, to: destination)
            guard let from = VTFrameProcessorFrame(buffer: source, presentationTimeStamp: picture.time),
                  let to = VTFrameProcessorFrame(buffer: destination, presentationTimeStamp: picture.time)
            else { throw FrameProcessingError.failed }
            let parameters = VTLowLatencySuperResolutionScalerParameters(sourceFrame: from, destinationFrame: to)
            try Task.checkCancellation()
            let ok = await withCheckedContinuation { done in
                processor.process(parameters: parameters) { _, error in done.resume(returning: error == nil) }
            }
            withExtendedLifetime(parameters) {}
            guard ok else { throw FrameProcessingError.failed }
            return FramePicture(buffer: destination, time: picture.time)
        }

        /// Varying extended rows are common even at ordinary 360p. Stage into
        /// the exact requested IOSurface layout without range or colour conversion.
        private func copyPlanes(_ source: CVPixelBuffer, to target: CVPixelBuffer) throws {
            guard FrameSize(source) == FrameSize(target),
                  CVPixelBufferGetPixelFormatType(source) == CVPixelBufferGetPixelFormatType(target),
                  CVPixelBufferGetPlaneCount(source) == 2, CVPixelBufferGetPlaneCount(target) == 2,
                  CVPixelBufferLockBaseAddress(source, .readOnly) == kCVReturnSuccess
            else { throw FrameProcessingError.signal }
            defer { CVPixelBufferUnlockBaseAddress(source, .readOnly) }
            guard CVPixelBufferLockBaseAddress(target, []) == kCVReturnSuccess else { throw FrameProcessingError.failed }
            defer { CVPixelBufferUnlockBaseAddress(target, []) }
            let bytes = CVPixelBufferGetWidth(source)
            for plane in 0..<2 {
                let rows = CVPixelBufferGetHeightOfPlane(source, plane)
                let read = CVPixelBufferGetBytesPerRowOfPlane(source, plane)
                let write = CVPixelBufferGetBytesPerRowOfPlane(target, plane)
                guard read >= bytes, write >= bytes, rows == CVPixelBufferGetHeightOfPlane(target, plane),
                      let from = CVPixelBufferGetBaseAddressOfPlane(source, plane),
                      let to = CVPixelBufferGetBaseAddressOfPlane(target, plane) else { throw FrameProcessingError.signal }
                for row in 0..<rows {
                    memcpy(to.advanced(by: row * write), from.advanced(by: row * read), bytes)
                }
            }
            guard CVPixelBufferFillExtendedPixels(target) == kCVReturnSuccess else { throw FrameProcessingError.signal }
        }
    }
}
#endif
