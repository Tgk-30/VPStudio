import AVFoundation
import Foundation
import Testing
@testable import VPStudio

@Suite("Native anamorphic rendition", .serialized)
struct NativeAnamorphicRenditionTests {
    @Test func videoConversionRetainsCodedSizeAndWideDisplaySize() async throws {
        let source = try Self.fixture()
        let result = try await Task.detached {
            try NativeVideoRendition.produce(input: NativeMediaInput(reader: NativeMediaFileReader(url: source)),
                trackIndex: 0, interval: 0..<2, fragmentIndex: 1, timestampShiftMicroseconds: 0)
        }.value
        #expect(result.configuration.width == 720 && result.configuration.height == 576)
        #expect(result.convertedFrames == 48)
        let description = try NativeMediaHLSVideoDescription(initialization: result.initialization)
        #expect(description.resolution == "1024x576")
        try await Self.readVideo(result.initialization + result.fragment.bytes, name: "conversion")
    }

    @Test func nativeMoviePublishesAnamorphicDisplayWithColdSeekCaptionsAndAudio() async throws {
        let source = try Self.fixture()
        let owner = try NativeMediaVODSession(maximumVideoLookahead: 0, memoryHeadroom: { true },
            readerFactory: { _ in try NativeMediaFileReader(url: source) })
        defer { owner.stop() }
        _ = try await owner.start(preparingSourceTime: 2.5)
        let master = String(decoding: try await owner.resource(.master), as: UTF8.self)
        #expect(master.contains("RESOLUTION=1024x576"))
        #expect(master.contains("avc1.") && !master.contains("vp09"))
        #expect(master.contains("mp4a.40.2") && master.contains("SUBTITLES="))
        let initialization = try await owner.resource(.initialization(track: 0))
        let audioInitialization = try await owner.resource(.initialization(track: 1))
        for sequence in [1, 0] {
            let video = try await owner.resource(.segment(track: 0, sequence: sequence))
            try await Self.readVideo(initialization + video, name: "owner-\(sequence)")
            let audio = try await owner.resource(.segment(track: 1, sequence: sequence))
            #expect(!audioInitialization.isEmpty && !audio.isEmpty)
            let caption = String(decoding: try await owner.resource(.subtitle(track: 2, sequence: sequence)), as: UTF8.self)
            #expect(caption.contains(sequence == 0 ? "Widescreen cue one" : "Widescreen cue two"))
        }
        #expect(owner.snapshot.videoEncodingAttempts == 2)
        await owner.shutdown()
        #expect(owner.snapshot.activeJobs == 0 && owner.snapshot.stopped)
    }

    private static func fixture() throws -> URL {
        try #require(Bundle(for: AnamorphicFixtureBundle.self)
            .url(forResource: "NativeMediaAnamorphicVP9Clock", withExtension: "mkv"))
    }

    private static func readVideo(_ data: Data, name: String) async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID())-\(name).mp4")
        defer { try? FileManager.default.removeItem(at: url) }
        try data.write(to: url)
        let asset = AVURLAsset(url: url)
        let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
        let format = try #require(try await track.load(.formatDescriptions).first)
        let coded = CMVideoFormatDescriptionGetDimensions(format)
        let display = CMVideoFormatDescriptionGetPresentationDimensions(format, usePixelAspectRatio: true, useCleanAperture: true)
        #expect(coded.width == 720 && coded.height == 576)
        #expect(abs(display.width / display.height - 16.0 / 9.0) < 0.0001)
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        ])
        reader.add(output)
        try #require(reader.startReading())
        var count = 0
        var previousTime: CMTime?
        while let sample = output.copyNextSampleBuffer() {
            let picture = try #require(CMSampleBufferGetImageBuffer(sample))
            #expect(CVPixelBufferGetWidth(picture) == 720 && CVPixelBufferGetHeight(picture) == 576)
            if let previousTime {
                #expect(abs(sample.presentationTimeStamp.seconds - previousTime.seconds - 1.0 / 24) < 0.0001)
            }
            previousTime = sample.presentationTimeStamp
            count += 1
        }
        #expect(reader.status == .completed && count == 48)
    }
}

private final class AnamorphicFixtureBundle {}
