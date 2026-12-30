import Foundation
import Libavcodec
import Libavformat
import Libavutil
import Testing
@testable import VPStudio

@Suite("Native static HDR metadata", .serialized)
struct NativeVideoHDRMetadataTests {
    @Test func firstSourceFrameSuppliesMissingStaticAuthorityButCannotOverrideTheContainer() async throws {
        try await Task.detached {
            let input = try Self.input()
            defer { input.cancel() }
            try input.withContext { context in
                let source = try NativeVideoHDRMetadata(stream: #require(context.pointee.streams[0]))
                let emptyContext = try #require(avformat_alloc_context())
                defer { avformat_free_context(emptyContext) }
                let stream = try #require(avformat_new_stream(emptyContext, nil))
                let empty = try NativeVideoHDRMetadata(stream: stream)
                var storage = av_frame_alloc()
                defer { av_frame_free(&storage) }
                let frame = try #require(storage)
                try Self.copy(try #require(source.mastering), kind: AV_FRAME_DATA_MASTERING_DISPLAY_METADATA, to: frame)
                try Self.copy(try #require(source.light), kind: AV_FRAME_DATA_CONTENT_LIGHT_LEVEL, to: frame)
                let adopted = try empty.adoptingInitialFrameMetadata(frame)
                #expect(adopted == source)
                let light = try #require(av_frame_get_side_data(frame, AV_FRAME_DATA_CONTENT_LIGHT_LEVEL))
                light.pointee.data.withMemoryRebound(to: AVContentLightMetadata.self, capacity: 1) { $0.pointee.MaxCLL += 1 }
                #expect(throws: NativeVideoHDRMetadata.Failure.self) { try source.adoptingInitialFrameMetadata(frame) }
                #expect(throws: NativeVideoHDRMetadata.Failure.self) { try adopted.validate(frame: frame) }
            }
        }.value
    }

    @Test func actualStaticMetadataSurvivesNativeParameterCopy() async throws {
        try await Task.detached {
            let input = try Self.input()
            defer { input.cancel() }
            try input.withContext { context in
                let original = try NativeVideoHDRMetadata(stream: #require(context.pointee.streams[0]))
                #expect(original.mastering != nil && original.light != nil)
                let container = try #require(avformat_alloc_context())
                defer { avformat_free_context(container) }
                let stream = try #require(avformat_new_stream(container, nil))
                try original.apply(to: stream.pointee.codecpar)
                #expect(try NativeVideoHDRMetadata(stream: stream) == original)
                var storage = av_frame_alloc()
                defer { av_frame_free(&storage) }
                let frame = try #require(storage)
                try original.validate(frame: frame) // Container authority does not require repeated frame side data.
                try Self.copy(try #require(original.light), kind: AV_FRAME_DATA_CONTENT_LIGHT_LEVEL, to: frame)
                try original.validate(frame: frame)
                let part = try #require(av_frame_get_side_data(frame, AV_FRAME_DATA_CONTENT_LIGHT_LEVEL))
                part.pointee.data.withMemoryRebound(to: AVContentLightMetadata.self, capacity: 1) { pointer in
                    pointer.pointee.MaxCLL += 1
                }
                #expect(throws: NativeVideoHDRMetadata.Failure.self) { try original.validate(frame: frame) }
            }
        }.value
    }

    @Test func missingAuthorityAndWrongSideDataSizeAreRejected() throws {
        let context = try #require(avformat_alloc_context())
        defer { avformat_free_context(context) }
        let stream = try #require(avformat_new_stream(context, nil))
        let empty = try NativeVideoHDRMetadata(stream: stream)
        var storage = av_frame_alloc()
        defer { av_frame_free(&storage) }
        let frame = try #require(storage)
        try Self.copy(Data(repeating: 0, count: MemoryLayout<AVContentLightMetadata>.size), kind: AV_FRAME_DATA_CONTENT_LIGHT_LEVEL, to: frame)
        #expect(throws: NativeVideoHDRMetadata.Failure.self) { try empty.validate(frame: frame) }
        _ = try #require(av_packet_side_data_new(&stream.pointee.codecpar.pointee.coded_side_data,
            &stream.pointee.codecpar.pointee.nb_coded_side_data, AV_PKT_DATA_CONTENT_LIGHT_LEVEL, 1, 0))
        #expect(throws: NativeVideoHDRMetadata.Failure.self) { try NativeVideoHDRMetadata(stream: stream) }
    }

    @Test func contradictoryLegacyAndCodedMetadataAreRejected() throws {
        let context = try #require(avformat_alloc_context())
        defer { avformat_free_context(context) }
        let stream = try #require(avformat_new_stream(context, nil))
        let size = MemoryLayout<AVContentLightMetadata>.size
        let legacy = try #require(av_stream_new_side_data(stream, AV_PKT_DATA_CONTENT_LIGHT_LEVEL, size))
        legacy.initialize(repeating: 0, count: size)
        let coded = try #require(av_packet_side_data_new(&stream.pointee.codecpar.pointee.coded_side_data,
            &stream.pointee.codecpar.pointee.nb_coded_side_data, AV_PKT_DATA_CONTENT_LIGHT_LEVEL, size, 0))
        coded.pointee.data.initialize(repeating: 0, count: size)
        #expect(try NativeVideoHDRMetadata(stream: stream).light != nil)
        coded.pointee.data.withMemoryRebound(to: AVContentLightMetadata.self, capacity: 1) { $0.pointee.MaxCLL = 1_000 }
        #expect(throws: NativeVideoHDRMetadata.Failure.self) { try NativeVideoHDRMetadata(stream: stream) }
    }

    private static func input() throws -> NativeMediaInput {
        let url = try #require(Bundle(for: HDRMetadataBundleMarker.self).url(forResource: "NativeMedia4KHDR10OpenGOPClock", withExtension: "mkv"))
        return try NativeMediaInput(reader: NativeMediaFileReader(url: url))
    }

    private static func copy(_ data: Data, kind: AVFrameSideDataType, to frame: UnsafeMutablePointer<AVFrame>) throws {
        let side = try #require(av_frame_new_side_data(frame, kind, data.count))
        data.withUnsafeBytes { side.pointee.data.update(from: $0.bindMemory(to: UInt8.self).baseAddress!, count: data.count) }
    }
}
private final class HDRMetadataBundleMarker: NSObject {}
