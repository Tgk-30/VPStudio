import CoreVideo
import Foundation
import Metal

/// Two full-resolution eyes in the source pixel format. Accessed by one render job at a time.
actor FrameStereo: FrameSynthesizing {
    static func maximumShift(width: Int) -> Float { min(12, Float(width) * 0.004) }

    static func eyePool(for source: CVPixelBuffer) throws -> FramePool {
        try FramePool([
            kCVPixelBufferWidthKey as String: CVPixelBufferGetWidth(source) * 2,
            kCVPixelBufferHeightKey as String: CVPixelBufferGetHeight(source),
            kCVPixelBufferPixelFormatTypeKey as String: CVPixelBufferGetPixelFormatType(source),
            kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any],
            kCVPixelBufferMetalCompatibilityKey as String: true
        ])
    }

    /// A busy GPU must not force a stereo surface to reinterpret an ordinary
    /// mono frame. Copy both eyes on the mirror thread without using Metal or
    /// waiting for the outstanding render. Only FrameSignal rasters reach here.
    static func neutral(_ picture: FramePicture, pool: FramePool) throws -> FramePicture {
        let source = picture.buffer
        let output = try pool.take(maximum: 3)
        let size = FrameSize(source)
        let format = CVPixelBufferGetPixelFormatType(source)
        guard FrameSize(output) == FrameSize(size.width * 2, size.height),
              CVPixelBufferGetPixelFormatType(output) == format,
              CVPixelBufferLockBaseAddress(source, .readOnly) == kCVReturnSuccess
        else { throw FrameProcessingError.failed }
        defer { CVPixelBufferUnlockBaseAddress(source, .readOnly) }
        guard CVPixelBufferLockBaseAddress(output, []) == kCVReturnSuccess else { throw FrameProcessingError.failed }
        defer { CVPixelBufferUnlockBaseAddress(output, []) }

        let planar = CVPixelBufferIsPlanar(source)
        // 420v and 420f each have width bytes per row in both Y and interleaved UV.
        let bytes = size.width * (planar ? 1 : 4)
        for plane in 0..<(planar ? 2 : 1) {
            let read = planar ? CVPixelBufferGetBaseAddressOfPlane(source, plane) : CVPixelBufferGetBaseAddress(source)
            let write = planar ? CVPixelBufferGetBaseAddressOfPlane(output, plane) : CVPixelBufferGetBaseAddress(output)
            let srcStride = planar ? CVPixelBufferGetBytesPerRowOfPlane(source, plane) : CVPixelBufferGetBytesPerRow(source)
            let dstStride = planar ? CVPixelBufferGetBytesPerRowOfPlane(output, plane) : CVPixelBufferGetBytesPerRow(output)
            let rows = planar ? CVPixelBufferGetHeightOfPlane(source, plane) : size.height
            guard let read, let write, srcStride >= bytes, dstStride >= 2 * bytes else { throw FrameProcessingError.failed }
            for row in 0..<rows {
                let input = read.advanced(by: row * srcStride)
                let left = write.advanced(by: row * dstStride)
                memcpy(left, input, bytes)
                memcpy(left.advanced(by: bytes), input, bytes)
            }
        }
        FrameSignal.copyAttachments(from: source, to: output)
        return FramePicture(buffer: output, time: picture.time, sideBySide: true)
    }

    private var resources: Resources?

    func stereo(_ picture: FramePicture, depth: FrameDepth?, strength: Float) async throws -> FramePicture {
        if resources == nil { resources = try Resources(source: picture.buffer) }
        guard let resources else { throw FrameProcessingError.failed }
        try Task.checkCancellation()
        return try await resources.draw(picture, depth: depth, strength: strength)
    }

    private final class Resources {
        let device: MTLDevice
        let queue: MTLCommandQueue
        let pipeline: MTLComputePipelineState
        let cache: CVMetalTextureCache
        let pool: FramePool
        var texture: MTLTexture?

        init(source: CVPixelBuffer) throws {
            var cache: CVMetalTextureCache?
            guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue(),
                  let shader = device.makeDefaultLibrary()?.makeFunction(name: "vpEstimatedEyes"),
                  CVMetalTextureCacheCreate(nil, nil, device, nil, &cache) == kCVReturnSuccess, let cache
            else { throw FrameProcessingError.unavailable }
            self.device = device
            self.queue = queue
            self.pipeline = try device.makeComputePipelineState(function: shader)
            self.cache = cache
            pool = try FrameStereo.eyePool(for: source)
        }

        private func map(_ depth: FrameDepth?) throws -> MTLTexture {
            let size = depth?.size ?? FrameSize(1, 1)
            if texture?.width != size.width || texture?.height != size.height {
                let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r32Float, width: size.width,
                                                                           height: size.height, mipmapped: false)
                descriptor.storageMode = .shared
                descriptor.usage = .shaderRead
                texture = device.makeTexture(descriptor: descriptor)
            }
            guard let texture else { throw FrameProcessingError.failed }
            let values = depth?.values ?? [0.5]
            values.withUnsafeBytes { pixels in
                if let base = pixels.baseAddress {
                    texture.replace(region: MTLRegionMake2D(0, 0, size.width, size.height), mipmapLevel: 0,
                                    withBytes: base, bytesPerRow: size.width * MemoryLayout<Float>.stride)
                }
            }
            return texture
        }

        private func plane(_ buffer: CVPixelBuffer, at index: Int, usage: MTLTextureUsage,
                           retaining held: inout [CVMetalTexture]) throws -> MTLTexture {
            let planar = CVPixelBufferIsPlanar(buffer)
            let format: MTLPixelFormat = planar ? (index == 0 ? .r8Unorm : .rg8Unorm) : .bgra8Unorm
            let w = planar ? CVPixelBufferGetWidthOfPlane(buffer, index) : CVPixelBufferGetWidth(buffer)
            let h = planar ? CVPixelBufferGetHeightOfPlane(buffer, index) : CVPixelBufferGetHeight(buffer)
            var ref: CVMetalTexture?
            let attributes = [kCVMetalTextureUsage: usage.rawValue] as CFDictionary
            guard CVMetalTextureCacheCreateTextureFromImage(nil, cache, buffer, attributes, format, w, h, index,
                                                           &ref) == kCVReturnSuccess,
                  let ref, let plane = CVMetalTextureGetTexture(ref) else { throw FrameProcessingError.unavailable }
            held.append(ref)
            return plane
        }

        func draw(_ picture: FramePicture, depth: FrameDepth?, strength: Float) async throws -> FramePicture {
            let source = picture.buffer
            let output = try pool.take()
            let depthTexture = try map(depth)
            guard let commands = queue.makeCommandBuffer() else { throw FrameProcessingError.failed }
            var held: [CVMetalTexture] = []
            let width = CVPixelBufferGetWidth(source)
            var limit = FrameStereo.maximumShift(width: width) / Float(width) * min(1, max(strength, 0))
            if depth == nil { limit = 0 }
            for index in 0..<max(1, CVPixelBufferGetPlaneCount(source)) {
                let input = try plane(source, at: index, usage: .shaderRead, retaining: &held)
                let result = try plane(output, at: index, usage: .shaderWrite, retaining: &held)
                guard let encoder = commands.makeComputeCommandEncoder() else { throw FrameProcessingError.failed }
                encoder.setComputePipelineState(pipeline)
                encoder.setTexture(input, index: 0)
                encoder.setTexture(depthTexture, index: 1)
                encoder.setTexture(result, index: 2)
                encoder.setBytes(&limit, length: MemoryLayout<Float>.size, index: 0)
                let group = MTLSize(width: pipeline.threadExecutionWidth, height: 8, depth: 1)
                encoder.dispatchThreads(MTLSize(width: result.width, height: result.height, depth: 1),
                                        threadsPerThreadgroup: group)
                encoder.endEncoding()
            }
            let ok = await withCheckedContinuation { ready in
                commands.addCompletedHandler { command in ready.resume(returning: command.status == .completed) }
                commands.commit()
            }
            withExtendedLifetime(held) {}
            guard ok else { throw FrameProcessingError.failed }
            FrameSignal.copyAttachments(from: source, to: output)
            return FramePicture(buffer: output, time: picture.time, sideBySide: true)
        }
    }
}
