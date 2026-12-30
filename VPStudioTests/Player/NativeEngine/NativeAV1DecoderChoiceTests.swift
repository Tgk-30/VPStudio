import CoreMedia
import CoreVideo
import Foundation
import Libavcodec
import Libavformat
import Libavutil
import Testing
@testable import VPStudio

/// Hardware is a stand-in here, so the choice and what follows it are the same
/// on any machine. Real hardware pictures are compared with dav1d's on the Mac
/// (review/fixes/av1-harness). The fixture has no audio track.
@Suite("AV1 hardware or software")
struct NativeAV1DecoderChoiceTests {
    private static let fixture = "NativeMediaAV1HDR10Clock.mkv"

    /// Hands out plain pictures of its own, failing where told to.
    private final class StandIn: NativeAV1Hardware {
        struct Failure: Error, CustomStringConvertible { let description = "stand-in failure" }
        var given: [CVPixelBuffer] = []
        let failsAt: Int?

        init(failsAt: Int? = nil) { self.failsAt = failsAt }

        func decode(_ packet: UnsafeMutablePointer<AVPacket>, into frame: UnsafeMutablePointer<AVFrame>) throws -> Bool {
            if given.count == failsAt { throw Failure() }
            var made: CVPixelBuffer?
            let attributes = [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary] as CFDictionary
            CVPixelBufferCreate(nil, 1_280, 720, kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange, attributes, &made)
            let image = made!
            given.append(image)
            frame.pointee.format = AV_PIX_FMT_VIDEOTOOLBOX.rawValue
            frame.pointee.data.3 = Unmanaged.passUnretained(image).toOpaque().assumingMemoryBound(to: UInt8.self)
            frame.pointee.pts = packet.pointee.pts
            frame.pointee.best_effort_timestamp = packet.pointee.pts
            frame.pointee.duration = packet.pointee.duration
            frame.pointee.color_range = AVCOL_RANGE_MPEG
            return true
        }

        func flush() {}
        func reopen() {}
    }

    private struct Result: @unchecked Sendable {
        var samples: [CMSampleBuffer] = []
        var hardware = false
        var reason: String?
        var times: [Double] { samples.map { CMSampleBufferGetPresentationTimeStamp($0).seconds } }
        var opening: Data { samples.first.map(NativeAV1DecoderChoiceTests.luma) ?? Data() }
    }

    private static func luma(_ sample: CMSampleBuffer) -> Data {
        let image = CMSampleBufferGetImageBuffer(sample)!
        CVPixelBufferLockBaseAddress(image, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(image, .readOnly) }
        return Data(bytes: CVPixelBufferGetBaseAddressOfPlane(image, 0)!, count: CVPixelBufferGetBytesPerRowOfPlane(image, 0) * 64)
    }

    /// The first 24 packets through the app's decoder, then a drain.
    private func decode(setting: Bool = true, hardware: @escaping @Sendable (AVCodecParameters) throws -> any NativeAV1Hardware) async throws -> Result {
        let input = try await NativeEngineFixtures.input(Self.fixture)
        return try await Task.detached {
            try input.withContext { context in
                let stream = context.pointee.streams[0]!
                try #require(stream.pointee.codecpar.pointee.codec_id == AV_CODEC_ID_AV1)
                let decoder = try NativeEngineVideoDecoder(stream: stream, hardwareDecodingEnabled: setting, av1Hardware: hardware)
                var result = Result(), packet = av_packet_alloc(), read = 0
                defer { av_packet_free(&packet) }
                while read < 24, av_read_frame(context, packet) >= 0 {
                    result.samples += try decoder.decode(packet)
                    av_packet_unref(packet)
                    read += 1
                }
                result.samples += try decoder.decode(nil)
                result.hardware = decoder.isHardware
                result.reason = decoder.av1SoftwareReason
                return result
            }
        }.value
    }

    @Test func aHardwarePictureReachesTheRendererUncopiedWithTheFilmsOwnColour() async throws {
        let standIn = StandIn()
        nonisolated(unsafe) let hardware = standIn
        let result = try await decode { _ in hardware }
        #expect(result.hardware && result.reason == nil)
        try #require(result.samples.count == 24 && standIn.given.count == 24)
        for (sample, image) in zip(result.samples, standIn.given) { #expect(CMSampleBufferGetImageBuffer(sample) === image) }
        #expect(result.times == result.times.sorted())
        let transfer = CVBufferCopyAttachment(standIn.given[0], kCVImageBufferTransferFunctionKey, nil) as? String
        #expect(transfer == kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ as String)
    }

    @Test func everyRefusalPlaysTheSamePicturesInSoftwareAndSaysWhy() async throws {
        let plain = try await decode(setting: false) { _ in
            Issue.record("The viewer's setting is off: hardware must not be asked")
            throw NativeAV1Refusal.notSupported
        }
        try #require(plain.samples.count == 24)
        #expect(!plain.hardware && plain.reason == "hardware decoding is off")

        let missing = try await decode { try NativeAV1HardwareDecoder(parameters: $0, isSupported: false) }
        #expect(!missing.hardware && missing.reason == "not supported here")

        let first = StandIn(failsAt: 0)
        nonisolated(unsafe) let failing = first
        let failed = try await decode { _ in failing }
        #expect(!failed.hardware && failed.reason == "stand-in failure" && first.given.isEmpty)

        for other in [missing, failed] {
            #expect(other.times == plain.times, "no picture lost, none shown twice")
            #expect(other.opening == plain.opening)
        }
    }

    /// The system's own answer decides; the film plays either way.
    @Test func thisMachinesAnswerPlaysTheFilm() async throws {
        let result = try await decode { try NativeAV1HardwareDecoder(parameters: $0) }
        #expect(result.samples.count == 24)
        #expect(result.hardware == (result.reason == nil))
        print("AV1_CHOICE supported=\(NativeAV1HardwareDecoder.isSupported) hardware=\(result.hardware) reason=\(result.reason ?? "none")")
    }
}
