import AVFoundation
import CoreVideo
import Foundation
import Testing
@testable import VPStudio

@MainActor
@Suite("Native HLS image-caption video rendition", .serialized, .timeLimit(.minutes(1)))
struct NativeBitmapVideoRenditionTests {
    @Test func alternateIsBoundToTheAlreadyOpenedLocalRepresentation() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "bitmap-pin-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "Same.mkv")
        let bytes = try Data(contentsOf: Self.stream("PGSRec709.mkv").streamURL)
        try bytes.write(to: file)
        let local = Fixtures.stream(url: file.absoluteString, fileName: file.lastPathComponent, debridService: "local")
        let original = try NativeMediaVODSession(stream: local, consumesBitmapSubtitles: true)
        defer { original.stop() }
        _ = try await original.start(preparingSourceTime: 5)
        #expect(original.canCreateBitmapVideoRendition(track: 1))
        #expect(!original.canCreateBitmapVideoRendition(track: 0))
        let rendition = try original.makeBitmapVideoRendition(track: 1)
        defer { rendition.stop() }
        try bytes.write(to: file, options: .atomic) // identical bytes at the same pathname, new inode
        await #expect(throws: NativeMediaFileReader.Failure.changedRepresentation) {
            _ = try await rendition.start(preparingSourceTime: 5)
        }
        #expect(rendition.transportSnapshot == nil && !original.snapshot.stopped)
        #expect(original.snapshot.videoEncodingAttempts == 0)
    }

    @Test func requestedRenditionDoesNotGuessTheMatrixOrDropAnUnknownTrack() async throws {
        let untagged = try NativeMediaVODSession(stream: Self.stream("PGSTrackSwitch.mkv"),
            consumesBitmapSubtitles: true, compositesBitmapTrack: 1)
        defer { untagged.stop() }
        await #expect(throws: NativeMediaVODSession.Failure.unsupported) {
            _ = try await untagged.start(preparingSourceTime: 10.75)
        }
        #expect(untagged.snapshot.videoEncodingAttempts == 0 && untagged.transportSnapshot == nil)

        let absent = try NativeMediaVODSession(stream: Self.stream("PGSRec709.mkv"),
            consumesBitmapSubtitles: true, compositesBitmapTrack: 3)
        defer { absent.stop() }
        await #expect(throws: NativeMediaVODSession.Failure.unsupported) {
            _ = try await absent.start(preparingSourceTime: 10.75)
        }
        #expect(absent.compositedBitmapTrack == nil && absent.transportSnapshot == nil)
    }

    @Test func actualDecodedAVPlayerFramesContainTheSelectedImagesAndClearWithoutACaptionOverlay() async throws {
        let stream = Self.stream("PGSRec709.mkv")
        let english = try NativeMediaVODSession(stream: stream, consumesBitmapSubtitles: true, compositesBitmapTrack: 1)
        defer { english.stop() }
        let url = try await english.start(preparingSourceTime: 10.75)
        #expect(english.compositedBitmapTrack == 1 && english.bitmapSubtitleTracks.map(\.index) == [1, 2])
        #expect(english.snapshot.videoEncodingAttempts == 1, "Startup should encode only the requested GOP, not the whole movie.")
        let first = try await Self.decode(url, owner: english, positions: [10.75, 11, 5, 39], export: "english")
        try #require(first.count == 4)
        for index in [0, 2] {
            let picture = first[index]
            #expect(picture.red.matches(77, 94, 230), "English red: \(picture.red)")
            #expect(picture.green.matches(103, 95, 82), "English green: \(picture.green)")
            #expect(picture.blue.isSlate && picture.gold.isSlate && picture.corner.isSlate)
        }
        #expect(first[1].allSlate)
        #expect(first[3].red.isSlate && first[3].green.isSlate)
        #expect(first[3].lateRed.matches(77, 94, 230) && first[3].lateGreen.matches(103, 94, 81))

        let french = try NativeMediaVODSession(stream: stream, consumesBitmapSubtitles: true, compositesBitmapTrack: 2)
        defer { french.stop() }
        let alternate = try await french.start(preparingSourceTime: 5)
        #expect(french.compositedBitmapTrack == 2 && alternate != url)
        let second = try #require(try await Self.decode(alternate, owner: french, positions: [5], export: "french").first)
        #expect(second.blue.matches(41, 235, 112), "French blue: \(second.blue)")
        #expect(second.gold.matches(134, 78, 133), "French yellow: \(second.gold)")
        #expect(second.red.isSlate && second.green.isSlate && second.corner.isSlate)

        let original = try NativeMediaVODSession(stream: stream, consumesBitmapSubtitles: true)
        defer { original.stop() }
        let plain = try await original.start(preparingSourceTime: 5)
        #expect(original.compositedBitmapTrack == nil && original.snapshot.videoEncodingAttempts == 0)
        let baseline = try #require(try await Self.decode(plain, owner: original, positions: [5], export: "default").first)
        #expect(baseline.allSlate)
    }

    private struct Sample: CustomStringConvertible {
        let y, u, v: Int
        var description: String { "(\(y), \(u), \(v))" }
        func matches(_ y: Int, _ u: Int, _ v: Int) -> Bool {
            abs(self.y - y) <= 4 && abs(self.u - u) <= 4 && abs(self.v - v) <= 4
        }
        var isSlate: Bool { matches(56, 136, 122) }
    }

    private struct Picture {
        let red, green, blue, gold, corner, lateRed, lateGreen: Sample
        var allSlate: Bool { [red, green, blue, gold, corner, lateRed, lateGreen].allSatisfy(\.isSlate) }
    }

    private static func decode(_ url: URL, owner: NativeMediaVODSession, positions: [TimeInterval],
                               export: String) async throws -> [Picture] {
        let item = NativeMediaVODPlayerItem(url: url, session: owner)
        let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        ])
        item.add(output)
        let player = AVPlayer(playerItem: item)
        player.isMuted = true
        defer { player.pause(); item.remove(output); player.replaceCurrentItem(with: nil) }
        try await AVPlayerEngine.waitUntilItemReady(player: player, timeout: 8)
        var pictures: [Picture] = []
        for target in positions {
            let request = AVPlayerSeekRequest(player: player, to: target)
            try #require(await request.wait(timeout: .seconds(6)) == .completed)
            let deadline = ContinuousClock.now + .seconds(3)
            var pts = CMTime.invalid
            var pixels: CVPixelBuffer?
            while pixels == nil, ContinuousClock.now < deadline {
                let frame = output.copyPixelBuffer(forItemTime: player.currentTime(), itemTimeForDisplay: &pts)
                if abs(pts.seconds - target) <= 0.001 { pixels = frame }
                if pixels == nil { try await Task.sleep(for: .milliseconds(20)) }
            }
            let picture = try #require(pixels, "No decoded presentation picture at \(target): \(pts.seconds)")
            try #require(CVPixelBufferGetWidth(picture) == 320 && CVPixelBufferGetHeight(picture) == 180)
            try #require(CVPixelBufferGetPixelFormatType(picture) == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange)
            try #require(CVPixelBufferLockBaseAddress(picture, .readOnly) == kCVReturnSuccess)
            defer { CVPixelBufferUnlockBaseAddress(picture, .readOnly) }
            let y = try #require(CVPixelBufferGetBaseAddressOfPlane(picture, 0)).assumingMemoryBound(to: UInt8.self)
            let uv = try #require(CVPixelBufferGetBaseAddressOfPlane(picture, 1)).assumingMemoryBound(to: UInt8.self)
            let yStride = CVPixelBufferGetBytesPerRowOfPlane(picture, 0)
            let uvStride = CVPixelBufferGetBytesPerRowOfPlane(picture, 1)
            func sample(_ x: Int, _ row: Int) -> Sample {
                let chroma = row / 2 * uvStride + (x & ~1)
                return .init(y: Int(y[row * yStride + x]), u: Int(uv[chroma]), v: Int(uv[chroma + 1]))
            }
            let visible = Picture(red: sample(72, 65), green: sample(88, 81),
                blue: sample(168, 36), gold: sample(183, 53), corner: sample(4, 4),
                lateRed: sample(212, 75), lateGreen: sample(226, 89))
            pictures.append(visible)
            #expect(player.rate == 0 && abs(player.currentTime().seconds - target) <= 0.001)
            print("Bitmap video PTS \(pts.seconds) red=\(visible.red) green=\(visible.green) blue=\(visible.blue) gold=\(visible.gold) corner=\(visible.corner) lateRed=\(visible.lateRed) lateGreen=\(visible.lateGreen)")
        }
        if let folder = ProcessInfo.processInfo.environment["VPSTUDIO_PGS_EXPORT"] {
            // Export only after testing real requests. The small simulator
            // control can replay the delivered bytes in a mounted AVKit
            // view with no access to the compositor or caption UI.
            let directory = URL(fileURLWithPath: folder).appending(path: "composited-" + export)
            let video = directory.appending(path: "t0")
            try FileManager.default.createDirectory(at: video, withIntermediateDirectories: true)
            let resources: [NativeMediaLoopbackResource] = [.master, .initialization(track: 0), .playlist(track: 0)]
                + (0..<30).map { .segment(track: 0, sequence: $0) }
            for resource in resources {
                try await owner.resource(resource).write(to: directory.appending(path: resource.path))
            }
        }
        return pictures
    }

    private static func stream(_ name: String) -> StreamInfo {
        let url = TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "Fixtures/NativeMedia/\(name)")
        return Fixtures.stream(url: url.absoluteString, fileName: url.lastPathComponent, debridService: "local")
    }
}
