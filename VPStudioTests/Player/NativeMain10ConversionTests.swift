import AVFoundation
import CoreVideo
import Foundation
import Testing
@testable import VPStudio

@Suite("Native real Main10 conversion", .serialized)
struct NativeMain10ConversionTests {
    @Test func longSourceDirectSessionCanBootstrapWithoutHidingItsActualRejection() async throws {
        let url = try #require(Bundle(for: Main10ConversionBundleMarker.self)
            .url(forResource: "NativeMedia4KHDR10OpenGOPClock80", withExtension: "mkv"))
        let stream = Fixtures.stream(url: url.absoluteString, quality: .uhd4k, codec: .h265, hdr: .hdr10,
            fileName: url.lastPathComponent, debridService: "local")
        let owner = try NativeMediaVODSession(stream: stream)
        do { _ = try await owner.start(preparingSourceTime: 1.25); await owner.shutdown() }
        catch { await owner.shutdown(); throw error }
    }

    @MainActor @Test(arguments: ["HDR10", "HLG"])
    func normalPreparerSupportsActualMain10OpenGOP(kind: String) async throws {
        let url = try #require(Bundle(for: Main10ConversionBundleMarker.self)
            .url(forResource: "NativeMedia4K\(kind)OpenGOPClock", withExtension: "mkv"))
        let stream = Fixtures.stream(url: url.absoluteString, quality: .uhd4k, codec: .h265,
            hdr: kind == "HDR10" ? .hdr10 : .hlg, fileName: url.lastPathComponent, debridService: "local")
        print("NATIVE_MAIN10_PHASE stage=prepare.begin kind=\(kind)")
        let prepared = try await AVPlayerEngine(resolveStream: { $0 }).prepare(stream: stream, remuxMatroska: true, sourceTime: 18.75,
            makePlayer: silentFixturePlayer)
        do {
            let player = try #require(prepared.avPlayer)
            try await AVPlayerEngine.waitUntilItemReady(player: player, timeout: 18)
            #expect(player.currentItem is NativeMediaVODPlayerItem)
            await AVPlayerEngine.discardPreparedSession(prepared)
            print("NATIVE_MAIN10_PHASE stage=prepare.complete kind=\(kind)")
        } catch {
            await AVPlayerEngine.discardPreparedSession(prepared)
            throw error
        }
    }

    @Test(arguments: ["HDR10", "HLG"], [0.0, 2, 18, 38])
    func nativeTenBitPicturesAndColourSurviveActualEncoding(kind: String, start: Double) async throws {
        print("NATIVE_MAIN10_PHASE stage=encode.begin kind=\(kind) start=\(start)")
        let began = ContinuousClock.now
        let result = try await Task.detached {
            let url = try #require(Bundle(for: Main10ConversionBundleMarker.self)
                .url(forResource: "NativeMedia4K\(kind)OpenGOPClock", withExtension: "mkv"))
            let opened = ContinuousClock.now
            let input = try NativeMediaInput(reader: NativeMediaFileReader(url: url))
            print("NATIVE_MAIN10_INPUT kind=\(kind) start=\(start) elapsed=\(ContinuousClock.now - opened)")
            return try NativeVideoRendition.produce(input: input, trackIndex: 0,
                interval: start..<min(40.021, start + 2), fragmentIndex: Int32(start / 2 + 1), timestampShiftMicroseconds: 83_000)
        }.value
        let elapsed = ContinuousClock.now - began
        #expect(result.convertedFrames == 48 && result.configuration.bitDepth == 10 && result.configuration.codec == .hevc)
        #expect(result.configuration.videoRange == (kind == "HDR10" ? "PQ" : "HLG"))
        let description = try NativeMediaHLSVideoDescription(initialization: result.initialization)
        #expect(description.width == 3_840 && description.height == 2_160 && description.codec.hasPrefix("hvc1.2."))
        #expect(description.videoRange == (kind == "HDR10" ? "PQ" : "HLG"))
        let root = try Self.root(), name = "\(kind)-\(start)"
        let url = root.appendingPathComponent(name + ".mp4")
        try (result.initialization + result.fragment.bytes).write(to: url)
        print("NATIVE_MAIN10_PHASE stage=decode.begin kind=\(kind) start=\(start)")
        let asset = AVURLAsset(url: url)
        let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
        let record = try await Task.detached {
            let reader = try AVAssetReader(asset: asset)
            let output = AVAssetReaderTrackOutput(track: track,
                outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange])
            reader.add(output); try #require(reader.startReading())
            defer { reader.cancelReading() }
            var frames = 0, levels = 0, first = 0.0, last = 0.0
            var primaries = "", transfer = ""
            while let sample = output.copyNextSampleBuffer() {
                try #require(frames < 49)
                let picture = try #require(CMSampleBufferGetImageBuffer(sample))
                try #require(CVPixelBufferGetPixelFormatType(picture) == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange)
                try #require(CVPixelBufferGetWidth(picture) == 3_840 && CVPixelBufferGetHeight(picture) == 2_160)
                let time = CMSampleBufferGetPresentationTimeStamp(sample).seconds
                if frames == 0 {
                    first = time
                    CVPixelBufferLockBaseAddress(picture, .readOnly)
                    defer { CVPixelBufferUnlockBaseAddress(picture, .readOnly) }
                    let bytes = try #require(CVPixelBufferGetBaseAddressOfPlane(picture, 0))
                        .advanced(by: 1_080 * CVPixelBufferGetBytesPerRowOfPlane(picture, 0)).assumingMemoryBound(to: UInt16.self)
                    let row = (0..<3_840).map { bytes[$0] >> 6 }
                    levels = Set(row).count
                    try row.withUnsafeBytes { try Data($0).write(to: root.appendingPathComponent(name + "-row.u16le")) }
                    let format = try #require(CMSampleBufferGetFormatDescription(sample))
                    primaries = CMFormatDescriptionGetExtension(format, extensionKey: kCMFormatDescriptionExtension_ColorPrimaries).map { String(describing: $0) } ?? "none"
                    transfer = CMFormatDescriptionGetExtension(format, extensionKey: kCMFormatDescriptionExtension_TransferFunction).map { String(describing: $0) } ?? "none"
                } else { #expect(time > last) }
                last = time; frames += 1
            }
            print("NATIVE_MAIN10_READER frames=\(frames) status=\(reader.status.rawValue) error=\(String(describing: reader.error))")
            try #require(reader.status == .completed)
            return ["frames": String(frames), "first": String(first), "last": String(last), "levels": String(levels),
                    "primaries": primaries, "transfer": transfer]
        }.value
        #expect(record["frames"] == "48" && Int(record["levels"]!)! > 256)
        #expect(record["primaries"] == kCVImageBufferColorPrimaries_ITU_R_2020 as String)
        #expect(record["transfer"] == (kind == "HDR10" ? kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ : kCVImageBufferTransferFunction_ITU_R_2100_HLG) as String)
        var data = record; data["renditionElapsedIncludingInputProbe"] = String(describing: elapsed)
        data["bytes"] = String(result.fragment.bytes.count); data["codec"] = description.codec
        data["masteringPresent"] = String(result.configuration.hdrMetadata.mastering != nil)
        data["lightPresent"] = String(result.configuration.hdrMetadata.light != nil)
        if kind == "HDR10" { #expect(result.configuration.hdrMetadata.mastering != nil && result.configuration.hdrMetadata.light != nil) }
        try JSONEncoder().encode(data).write(to: root.appendingPathComponent(name + ".json"))
        print("NATIVE_MAIN10_ENCODED kind=\(kind) start=\(start) frames=\(result.convertedFrames) elapsed=\(elapsed) levels=\(record["levels"]!) range=\(description.videoRange ?? "none")")
        print("NATIVE_MAIN10_PHASE stage=decode.complete kind=\(kind) start=\(start)")
    }

    private static func root() throws -> URL {
        let url = try #require(FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first)
            .appendingPathComponent("NativeMain10QA", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}

private final class Main10ConversionBundleMarker: NSObject {}
