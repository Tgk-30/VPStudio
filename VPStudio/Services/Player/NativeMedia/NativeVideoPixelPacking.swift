import Foundation
import Libavutil
import Libswscale

/// Layout conversion only: planar ten-bit YUV -> interleaved P010 for Apple's
/// HEVC encoder. No scaling, tone mapping, colour transform or precision drop.
final class NativeVideoPixelPacking {
    enum Failure: Error { case unsupported, allocation, invalidFrame, conversion }
    private let context: OpaquePointer
    private var storage: UnsafeMutablePointer<AVFrame>?
    private let width: Int32
    private let height: Int32

    init(width: Int32, height: Int32) throws {
        guard width > 0, height > 0, width <= 4_096, height <= 2_160,
              width % 2 == 0, height % 2 == 0 else { throw Failure.unsupported }
        guard let context = sws_getContext(width, height, AV_PIX_FMT_YUV420P10LE,
            width, height, AV_PIX_FMT_P010LE, SWS_POINT | SWS_BITEXACT, nil, nil, nil) else { throw Failure.allocation }
        let frame = av_frame_alloc()
        guard let frame else { sws_freeContext(context); throw Failure.allocation }
        frame.pointee.width = width; frame.pointee.height = height; frame.pointee.format = AV_PIX_FMT_P010LE.rawValue
        guard av_frame_get_buffer(frame, 32) >= 0 else {
            var value: UnsafeMutablePointer<AVFrame>? = frame
            av_frame_free(&value); sws_freeContext(context); throw Failure.allocation
        }
        self.context = context; self.width = width; self.height = height; storage = frame
    }

    deinit { av_frame_free(&storage); sws_freeContext(context) }

    func convert(_ input: UnsafeMutablePointer<AVFrame>) throws -> UnsafeMutablePointer<AVFrame> {
        guard let output = storage, input.pointee.format == AV_PIX_FMT_YUV420P10LE.rawValue,
              input.pointee.width == width, input.pointee.height == height,
              input.pointee.data.0 != nil, input.pointee.data.1 != nil, input.pointee.data.2 != nil,
              input.pointee.linesize.0 >= width * 2, input.pointee.linesize.1 >= width,
              input.pointee.linesize.2 >= width, av_frame_make_writable(output) >= 0 else { throw Failure.invalidFrame }
        let sources = [input.pointee.data.0, input.pointee.data.1, input.pointee.data.2, nil]
            .map { $0.map { UnsafePointer($0) } }
        let strides = [input.pointee.linesize.0, input.pointee.linesize.1, input.pointee.linesize.2, 0]
        let destinations = [output.pointee.data.0, output.pointee.data.1, nil, nil]
        let result = sws_scale(context, sources, strides, 0, height, destinations,
                               [output.pointee.linesize.0, output.pointee.linesize.1, 0, 0])
        guard result == height else { throw Failure.conversion }
        // Reusing a frame must not accumulate a previous frame's side data.
        while output.pointee.nb_side_data > 0 {
            av_frame_remove_side_data(output, output.pointee.side_data[0]!.pointee.type)
        }
        guard av_frame_copy_props(output, input) >= 0 else { throw Failure.allocation }
        return output
    }
}
