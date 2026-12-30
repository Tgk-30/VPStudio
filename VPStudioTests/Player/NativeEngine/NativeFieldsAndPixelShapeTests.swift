import CoreMedia
import CoreVideo
import Foundation
import Testing
@testable import VPStudio

/// Two questions the YAWF Player's round put to this engine, with its films (`Fixtures/NativeMedia/NativeFieldsAndPixelShape.md`).
@MainActor
@Suite("Native engine fields and pixel shape", .serialized)
struct NativeFieldsAndPixelShapeTests {
    /// H.264 whose fields are pictures of their own: both in one packet, and each in its own.
    nonisolated static let films = ["fields-together.mp4", "fields-apart.ts"]

    private func open(_ film: String, hardware: Bool = true) async throws -> (NativeEnginePipeline, NativeEnginePipeline.Opened) {
        let pipeline = NativeEnginePipeline(input: try await ContainerFixtures.open(film), hardwareDecodingEnabled: hardware)
        return (pipeline, try await Task.detached { try pipeline.open() }.value)
    }

    /// The number of the field a picture shows: eight columns in Gray code across the upper half, white for a one.
    private func number(_ sample: CMSampleBuffer) -> Int {
        guard let grid = CMSampleBufferGetImageBuffer(sample).flatMap(StereoLayoutGuess.lumaGrid) else { return -1 }
        let row = StereoLayoutGuess.gridHeight / 4 * StereoLayoutGuess.gridWidth
        var code = (0..<8).reduce(0) { $0 | (grid[row + (2 * $1 + 1) * StereoLayoutGuess.gridWidth / 16] > 128 ? 1 << $1 : 0) }
        for shift in [4, 2, 1] { code ^= code >> shift }
        return code
    }

    private func pictures(_ film: String, from place: Double, limit: Int = .max,
                          hardware: Bool = true) async throws -> [(number: Int, time: Double)] {
        let (pipeline, opened) = try await open(film, hardware: hardware)
        defer { pipeline.stop() }
        try #require(opened.decodesVideo, "\(film) is taken for a film without fields: the system shows both at once, combed")
        pipeline.start(at: place)
        var pictures: [(number: Int, time: Double)] = []
        _ = await NativeEngineFixtures.wait(15) {
            while pictures.count < limit, let sample = pipeline.video.pop() {
                pipeline.consumed()
                pictures.append((number(sample), CMSampleBufferGetPresentationTimeStamp(sample).seconds))
            }
            return pictures.count >= limit || pipeline.video.isDrained
        }
        return pictures
    }

    private func expectEveryField(_ pictures: [(number: Int, time: Double)]) throws {
        let first = try #require(pictures.first).time
        #expect(pictures.map(\.number) == Array(0..<150))
        #expect(pictures.allSatisfy { abs($0.time - first - Double($0.number) / 50) < 0.001 }, "\(pictures)")
    }

    @Test(arguments: films)
    func everyFieldIsAPictureInItsTurn(film: String) async throws {
        try expectEveryField(try await pictures(film, from: 0))
    }

    @Test(arguments: films)
    func aJumpLandsOnItsField(film: String) async throws {
        let first = try #require(try await pictures(film, from: 0, limit: 1).first).time
        let pictures = try await pictures(film, from: first + 1.5, limit: 20)
        #expect(pictures.map(\.number) == Array(75..<95), "\(pictures)")
    }

    /// Tells the two halves of the question apart: is it the decoder that can't do it, or the choice of the way?
    @Test func ourOwnDecoderFindsBothFieldsInOnePacket() async throws {
        try expectEveryField(try await pictures("fields-together.mp4", from: 0, hardware: false))
    }

    /// 352 x 288 with pixels of 64:33, said only inside the H.264 stream. A transport stream is always decoded here; the MP4
    /// goes to the system packed, or is decoded here when the hardware is not to be used.
    @Test(arguments: [("wide-pixels.ts", true, true), ("wide-pixels-packed.mp4", true, false), ("wide-pixels-packed.mp4", false, true)])
    func theShapeInsideTheStreamIsKept(film: String, hardware: Bool, decodes: Bool) async throws {
        let (pipeline, opened) = try await open(film, hardware: hardware)
        defer { pipeline.stop() }
        try #require(opened.decodesVideo == decodes, "the film took the other way")
        #expect(abs((opened.pixelAspect ?? 1) - 64.0 / 33) < 0.001, "the page hears \(String(describing: opened.pixelAspect))")
        pipeline.start(at: 0)
        try #require(await NativeEngineFixtures.wait(10) { pipeline.video.level.count > 0 })
        let sample = try #require(pipeline.video.pop())
        let shape: [String: Any]?, across: CFString, down: CFString
        if decodes {
            let picture = try #require(CMSampleBufferGetImageBuffer(sample))
            shape = CVBufferCopyAttachment(picture, kCVImageBufferPixelAspectRatioKey, nil) as? [String: Any]
            (across, down) = (kCVImageBufferPixelAspectRatioHorizontalSpacingKey, kCVImageBufferPixelAspectRatioVerticalSpacingKey)
        } else {
            let format = try #require(CMSampleBufferGetFormatDescription(sample))
            shape = CMFormatDescriptionGetExtension(format, extensionKey: kCMFormatDescriptionExtension_PixelAspectRatio) as? [String: Any]
            (across, down) = (kCMFormatDescriptionKey_PixelAspectRatioHorizontalSpacing,
                              kCMFormatDescriptionKey_PixelAspectRatioVerticalSpacing)
        }
        #expect(shape?[across as String] as? Int == 64, "\(String(describing: shape))")
        #expect(shape?[down as String] as? Int == 33, "\(String(describing: shape))")
    }
}
