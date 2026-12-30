import Foundation
import Libavutil
import Testing
@testable import VPStudio

@Suite("Native ten-bit pixel packing", .serialized)
struct NativeVideoPixelPackingTests {
    @Test func packingRetainsEveryLogicalSampleAndFramePropertiesAcrossReuse() throws {
        var allocation = av_frame_alloc()
        defer { av_frame_free(&allocation) }
        let frame = try #require(allocation)
        frame.pointee.format = AV_PIX_FMT_YUV420P10LE.rawValue; frame.pointee.width = 8; frame.pointee.height = 4
        try #require(av_frame_get_buffer(frame, 32) >= 0)
        frame.pointee.color_primaries = AVCOL_PRI_BT2020; frame.pointee.color_trc = AVCOL_TRC_SMPTE2084
        frame.pointee.colorspace = AVCOL_SPC_BT2020_NCL; frame.pointee.color_range = AVCOL_RANGE_MPEG
        frame.pointee.pts = 123_456; frame.pointee.duration = 3_750
        let side = try #require(av_frame_new_side_data(frame, AV_FRAME_DATA_CONTENT_LIGHT_LEVEL, 8))
        side.pointee.data.initialize(repeating: 7, count: 8)
        let planes = [frame.pointee.data.0, frame.pointee.data.1, frame.pointee.data.2]
        let strides = [frame.pointee.linesize.0, frame.pointee.linesize.1, frame.pointee.linesize.2]
        let converter = try NativeVideoPixelPacking(width: 8, height: 4)
        for iteration in 0..<2 {
            for plane in 0..<3 {
                let width = plane == 0 ? 8 : 4, height = plane == 0 ? 4 : 2
                for row in 0..<height {
                    let values = UnsafeMutableRawPointer(try #require(planes[plane])).advanced(by: row * Int(strides[plane])).assumingMemoryBound(to: UInt16.self)
                    for column in 0..<width { values[column] = UInt16((plane * 313 + row * 101 + column * 47 + iteration * 31) % 1_024) }
                }
            }
            let result = try converter.convert(frame)
            #expect(result.pointee.format == AV_PIX_FMT_P010LE.rawValue && result.pointee.pts == 123_456)
            #expect(result.pointee.duration == 3_750 && result.pointee.color_primaries == AVCOL_PRI_BT2020)
            #expect(result.pointee.color_trc == AVCOL_TRC_SMPTE2084 && result.pointee.nb_side_data == 1)
            for plane in 0..<3 {
                let width = plane == 0 ? 8 : 4, height = plane == 0 ? 4 : 2
                for row in 0..<height {
                    let input = UnsafeMutableRawPointer(try #require(planes[plane])).advanced(by: row * Int(strides[plane])).assumingMemoryBound(to: UInt16.self)
                    let output = UnsafeMutableRawPointer(try #require(plane == 0 ? result.pointee.data.0 : result.pointee.data.1))
                        .advanced(by: row * Int(plane == 0 ? result.pointee.linesize.0 : result.pointee.linesize.1)).assumingMemoryBound(to: UInt16.self)
                    for column in 0..<width {
                        let packed = output[plane == 0 ? column : column * 2 + plane - 1]
                        #expect(packed >> 6 == input[column] && packed & 63 == 0)
                    }
                }
            }
        }
    }

    @Test func invalidGeometryIsNotSilentlyResized() {
        for (width, height): (Int32, Int32) in [(0, 4), (7, 4), (8, 3), (8_192, 4), (8, 4_320)] {
            #expect(throws: NativeVideoPixelPacking.Failure.unsupported) { try NativeVideoPixelPacking(width: width, height: height) }
        }
    }
}
