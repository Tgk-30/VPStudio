import AVFoundation
import CoreGraphics
import Foundation
import Testing
@testable import VPStudio

@Suite("Continue Watching rejects empty captured artwork", .serialized)
struct ResumeFrameArtworkQualityTests {
    @Test(arguments: [Sample.black, .solidColor, .edgeArtifact, .sparseSlate])
    func rejectsNearlyEmptyResumeArtWithoutChangingOrdinaryFrameEncoding(sample: Sample) throws {
        let image = try sample.image()
        #expect(FrameCaptureService.encodeResumeJPEG(image) == nil)
        // Scrub previews and all non-resume callers keep the original pixels.
        #expect(FrameCaptureService.encodeJPEG(image) != nil)
    }

    @Test(arguments: [Sample.darkScene, .letterboxedScene, .equalLumaColor])
    func preservesDarkLetterboxedAndColorOnlyScenes(sample: Sample) throws {
        let image = try sample.image()
        let jpeg = try #require(FrameCaptureService.encodeResumeJPEG(image))
        let thumbnail = try #require(SecureArtworkImagePolicy.decodedThumbnail(from: jpeg, maximumPixelSize: 768))
        #expect(FrameCaptureService.isUsableResumeArtwork(thumbnail))
    }

    @Test func legacyBlankFileIsOnlyIgnoredAndAnAtomicReplacementInvalidatesItsRejection() async throws {
        try await Task.detached {
            let mediaID = "qa-resume-frame-quality-\(UUID())"
            let episodeID = "s2e8"
            let legacy = try #require(FrameCaptureService.encodeJPEG(try Sample.black.image()))
            let path = try #require(FrameCaptureService.store(jpegData: legacy, mediaId: mediaID, episodeId: episodeID))
            defer { FrameCaptureService.removeFrame(mediaId: mediaID, episodeId: episodeID) }
            let url = URL(fileURLWithPath: path)
            let watchedAt = Date(timeIntervalSince1970: 1_700_000_100)
            var history = WatchHistory(id: "history", mediaId: mediaID, episodeId: episodeID,
                title: "Quiet Harbour", progress: 66, duration: 160, watchedAt: watchedAt, isCompleted: false)
            history.lastFrameImagePath = path
            let reference = try #require(SavedFrameArtworkReference(history: history))
            try FileManager.default.setAttributes([.modificationDate: watchedAt], ofItemAtPath: path)
            // The old loader could decode and display this file; this is not
            // a failure to read corrupt bytes.
            #expect(SecureArtworkImagePolicy.decodedThumbnail(from: legacy) != nil)
            #expect(LocalFrameArtworkCache.resolvedImage(for: reference) == nil)
            #expect(LocalFrameArtworkCache.resolvedImage(for: reference) == nil)
            #expect(try Data(contentsOf: url) == legacy)

            let scene = try #require(FrameCaptureService.encodeResumeJPEG(try Sample.darkScene.image()))
            #expect(FrameCaptureService.store(jpegData: scene, mediaId: mediaID, episodeId: episodeID) == path)
            try FileManager.default.setAttributes([.modificationDate: watchedAt.addingTimeInterval(2)], ofItemAtPath: path)
            let resolved = try #require(LocalFrameArtworkCache.resolvedImage(for: reference))
            #expect(FrameCaptureService.isUsableResumeArtwork(resolved))
            #expect(history.watchedAt == watchedAt && history.progress == 66)
            #expect(FrameCaptureService.encodeResumeJPEG(try Sample.sparseSlate.image()) == nil)
            #expect(try Data(contentsOf: url) == scene)
        }.value
    }

    // This optional offline probe exercises AVAssetImageGenerator itself
    // rather than creating an AVPlayer, which could activate audio output.
    @Test func actualLocalVideoAllowsPictureButNotBlackFrameWhenFixtureIsSupplied() async throws {
        guard let path = ProcessInfo.processInfo.environment["VPSTUDIO_SILENT_RESUME_FRAME_VIDEO"] else { return }
        let asset = AVURLAsset(url: URL(fileURLWithPath: path))
        let generator = AVAssetImageGenerator(asset: asset)
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        let blackTime = CMTime(seconds: 1, preferredTimescale: 600)
        let pictureTime = CMTime(seconds: 5, preferredTimescale: 600)
        let rawBlack = try await generator.image(at: blackTime).image
        let rawPicture = try await generator.image(at: pictureTime).image
        #expect(FrameCaptureService.encodeJPEG(rawBlack) != nil)
        #expect(!FrameCaptureService.isUsableResumeArtwork(rawBlack))
        #expect(FrameCaptureService.isUsableResumeArtwork(rawPicture))
        #expect(await FrameCaptureService.captureAVPlayerFrameJPEG(asset: asset, at: blackTime) == nil)
        #expect(await FrameCaptureService.captureAVPlayerFrameJPEG(asset: asset, at: pictureTime) != nil)
        print("RESUME_FRAME_REAL_VIDEO black=decodedRejected scene=decodedAccepted")
    }

    enum Sample: Sendable {
        case black, solidColor, edgeArtifact, sparseSlate, darkScene, letterboxedScene, equalLumaColor

        func image() throws -> CGImage {
            let bounds = CGRect(x: 0, y: 0, width: 320, height: 180)
            let color = try #require(CGColorSpace(name: CGColorSpace.sRGB))
            let context = try #require(CGContext(data: nil, width: 320, height: 180, bitsPerComponent: 8,
                bytesPerRow: 0, space: color, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
            func fill(_ rect: CGRect, red: CGFloat, green: CGFloat, blue: CGFloat) {
                context.setFillColor(red: red, green: green, blue: blue, alpha: 1)
                context.fill(rect)
            }
            fill(bounds, red: 0, green: 0, blue: 0)
            switch self {
            case .black: break
            case .solidColor:
                fill(bounds, red: 0.3, green: 0.03, blue: 0.1)
            case .edgeArtifact:
                fill(CGRect(x: 0, y: 0, width: 320, height: 3), red: 1, green: 1, blue: 1)
            case .sparseSlate:
                fill(CGRect(x: 143, y: 86, width: 16, height: 6), red: 0.95, green: 0.95, blue: 0.95)
            case .darkScene:
                fill(bounds, red: 0.026, green: 0.039, blue: 0.048)
                fill(CGRect(x: 89, y: 42, width: 124, height: 70), red: 0.052, green: 0.073, blue: 0.102)
            case .letterboxedScene:
                fill(CGRect(x: 0, y: 22, width: 320, height: 136), red: 0.06, green: 0.08, blue: 0.1)
                fill(CGRect(x: 91, y: 55, width: 144, height: 68), red: 0.13, green: 0.08, blue: 0.062)
            case .equalLumaColor:
                fill(bounds, red: 0.8, green: 0, blue: 0)
                fill(CGRect(x: 160, y: 0, width: 160, height: 180), red: 0, green: 0.238, blue: 0)
            }
            return try #require(context.makeImage())
        }
    }
}
