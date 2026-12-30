import CEdge264
import CoreMedia
import CoreVideo
import Foundation
import Libavutil

/// Confined to the native video decode worker. Never give the decoder a
/// Swift object pointer, or retain a borrowed plane across the next C call.
final class NativeMVCDecoder {
    private var decoder: OpaquePointer?
    private var token = 0
    private var pending = [Int: CMSampleTimingInfo]()
    private let width: Int
    private let height: Int
    private let base: AVRational
    private let period: CMTime
    private let metadata: NativeEngineFrameMetadata?
    private var tags: UnsafeMutablePointer<AVFrame>?
    private let pool: CVPixelBufferPool
    private var description: CMVideoFormatDescription?

    init(width: Int, height: Int, timeBase: AVRational, period: CMTime,
         parameters: [NativeMVCNAL], fullRange: Bool = false,
         metadata: NativeEngineFrameMetadata? = nil) throws {
        guard (2...1920).contains(width), (2...1088).contains(height), (width | height) & 1 == 0,
              timeBase.num > 0, timeBase.den > 0 else { throw NativeMVCFallback.unsupported }
        self.width = width
        self.height = height
        self.base = timeBase
        self.period = period
        self.metadata = metadata
        let type = fullRange ? kCVPixelFormatType_420YpCbCr8BiPlanarFullRange : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        let attributes: [CFString: Any] = [
            kCVPixelBufferWidthKey: width * 2, kCVPixelBufferHeightKey: height,
            kCVPixelBufferPixelFormatTypeKey: type, kCVPixelBufferMetalCompatibilityKey: true,
            kCVPixelBufferIOSurfacePropertiesKey: [:] as [String: Any]
        ]
        var created: CVPixelBufferPool?
        guard CVPixelBufferPoolCreate(nil, nil, attributes as CFDictionary, &created) == kCVReturnSuccess,
              let created else { throw NativeMVCFallback.unsupported }
        self.pool = created
        var settings = Edge264Settings()
        settings.n_threads = 1
        settings.max_level = 42
        guard edge264_open(&decoder, &settings) == 0, decoder != nil else { throw NativeMVCFallback.unsupported }
        if metadata != nil {
            tags = av_frame_alloc() // unspecified per-frame overrides; use the track colour and aspect
            guard tags != nil else { throw NativeMVCFallback.unsupported }
        }
        for parameter in parameters where parameter.parameter {
            let result = parameter.bytes.withUnsafeBufferPointer {
                edge264_decode_nal(decoder, $0.baseAddress, $0.count, nil, nil)
            }
            guard result == 0 else { throw NativeMVCFallback.unsupported }
        }
    }

    deinit {
        if decoder != nil { edge264_close(&decoder) }
        if tags != nil { av_frame_free(&tags) }
    }

    func decode(_ unit: NativeMVCPairing.Unit?) throws -> [CMSampleBuffer] {
        var output = [CMSampleBuffer]()
        guard let unit else {
            edge264_end_stream(decoder)
            try receive(into: &output)
            guard pending.isEmpty else { throw NativeMVCFallback.incomplete }
            return output
        }
        let pts = NativeEngineSamples.time(unit.pts, base)
        let duration = NativeEngineSamples.time(unit.duration, base, allowZero: false)
        guard pts.isNumeric, pending.count < 24 else { throw NativeMVCFallback.incomplete }
        token += 1
        pending[token] = CMSampleTimingInfo(duration: duration.isNumeric ? duration : period,
                                           presentationTimeStamp: pts, decodeTimeStamp: .invalid)
        for nal in unit.nals {
            var attempts = 0
            while true {
                let status = nal.bytes.withUnsafeBufferPointer {
                    edge264_decode_nal(decoder, $0.baseAddress, $0.count, nil, UnsafeMutableRawPointer(bitPattern: token))
                }
                if status == 0 { break }
                guard status == EDGE264_FULL || status == EDGE264_DRAINFORMAT else {
                    throw status == EDGE264_BADSTREAM ? NativeMVCFallback.incomplete : .unsupported
                }
                attempts += 1
                guard attempts <= 2 else { throw NativeMVCFallback.incomplete }
                try receive(into: &output)
            }
        }
        try receive(into: &output)
        return output
    }

    private func receive(into output: inout [CMSampleBuffer]) throws {
        var frame = Edge264Frame()
        while true {
            let result = edge264_get_frame(decoder, &frame)
            if result == EDGE264_NOFRAME { return }
            guard result == 0 else { throw NativeMVCFallback.unsupported }
            guard frame.frame_flags & UInt32(EDGE264_FRM_INTERLACED) == 0 else { throw NativeMVCFallback.interlaced }
            guard frame.frame_flags & UInt32(EDGE264_FRM_CONCEALED | EDGE264_FRM_OUTOFORDER) == 0,
                  frame.fmt.is_mvc != 0, frame.fmt.width == width, frame.fmt.height == height,
                  var timing = pending.removeValue(forKey: Int(bitPattern: frame.frame_ref)) else {
                throw NativeMVCFallback.incomplete
            }
            let image = try copy(&frame)
            if let metadata, let tags { metadata.attach(tags, to: image) }
            CVBufferSetAttachment(image, kCVImageBufferFieldCountKey, 1 as CFNumber, .shouldPropagate)
            if description == nil {
                guard CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: image,
                        formatDescriptionOut: &description) == noErr else { throw NativeMVCFallback.unsupported }
            }
            var sample: CMSampleBuffer?
            guard let description, CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: image,
                formatDescription: description, sampleTiming: &timing, sampleBufferOut: &sample) == noErr,
                  let sample else { throw NativeMVCFallback.unsupported }
            output.append(sample)
        }
    }

    private func copy(_ frame: inout Edge264Frame) throws -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer) == kCVReturnSuccess, let buffer,
              CVPixelBufferLockBaseAddress(buffer, []) == kCVReturnSuccess else { throw NativeMVCFallback.unsupported }
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard CVPixelBufferGetPlaneCount(buffer) == 2,
              let y = CVPixelBufferGetBaseAddressOfPlane(buffer, 0), let uv = CVPixelBufferGetBaseAddressOfPlane(buffer, 1),
              vp_mvc_pack_nv12(&frame, y.assumingMemoryBound(to: UInt8.self), CVPixelBufferGetBytesPerRowOfPlane(buffer, 0),
                               uv.assumingMemoryBound(to: UInt8.self), CVPixelBufferGetBytesPerRowOfPlane(buffer, 1)) != 0
        else { throw NativeMVCFallback.incomplete }
        return buffer
    }
}
