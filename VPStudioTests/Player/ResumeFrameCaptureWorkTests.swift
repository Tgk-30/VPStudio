import AVFoundation
import CoreGraphics
import CoreVideo
import Foundation
import ImageIO
import Testing
@testable import VPStudio

@Suite("Independent resume artwork")
@MainActor
struct ResumeFrameCaptureWorkTests {
    @Test func heldArtworkDoesNotHoldTheSQLiteCheckpoint() async throws {
        let slot = ResumeFrameCaptureSlot()
        let (inside, entered) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingOldest(1))
        let (blocked, unblock) = AsyncStream<Void>.makeStream()
        let (done, finished) = AsyncStream<Bool>.makeStream(bufferingPolicy: .bufferingOldest(1))
        defer { slot.retire(); unblock.finish() }
        let started = slot.start { owns in
            #expect(owns())
            entered.yield(())
            for await _ in blocked {}
            finished.yield(owns())
        }
        try #require(started)
        for await _ in inside { break }
        #expect(!slot.start { _ in Issue.record("Only one artwork job may own a capture") })

        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        let queue = PlaybackCheckpointQueue()
        let snapshot = WatchHistory(id: "latest", mediaId: "series-tt3541982", episodeId: "s2e1",
            title: "The current episode", progress: 47.5, duration: 64, watchedAt: Date(), isCompleted: false)
        let checkpoint = queue.enqueue(checkpoint: .init(mediaID: snapshot.mediaId, episodeID: snapshot.episodeId)) {
            do { try await database.saveWatchHistory(snapshot) }
            catch { Issue.record(error) }
        }
        await checkpoint.value
        let row = try await database.fetchWatchHistory(mediaId: snapshot.mediaId, episodeId: snapshot.episodeId)
        #expect(WatchProgressResumePolicy.resumeTime(for: row) == 47.5)
        #expect(!slot.start { _ in Issue.record("History completion must not replace the active artwork job") })
        slot.retire()
        unblock.finish()
        for await owns in done {
            #expect(!owns)
            break
        }
    }

    @Test func retiredCaptureCannotClaimOrClearItsReplacement() async throws {
        let slot = ResumeFrameCaptureSlot()
        let (firstStarted, announceFirst) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingOldest(1))
        let (firstGate, releaseFirst) = AsyncStream<Void>.makeStream()
        let (firstEnded, announceFirstEnd) = AsyncStream<Bool>.makeStream(bufferingPolicy: .bufferingOldest(1))
        let (nextStarted, announceNext) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingOldest(1))
        let (nextGate, releaseNext) = AsyncStream<Void>.makeStream()
        defer { slot.retire(); releaseFirst.finish(); releaseNext.finish() }
        let first = slot.start { owns in
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                // The controlled worker can ignore task cancellation until
                // a system decoder relinquishes its callback.
                Task.detached {
                    announceFirst.yield(())
                    for await _ in firstGate {}
                    continuation.resume()
                }
            }
            announceFirstEnd.yield(owns())
        }
        try #require(first)
        for await _ in firstStarted { break }
        slot.retire()
        let second = slot.start { owns in
            #expect(owns())
            announceNext.yield(())
            for await _ in nextGate {}
        }
        try #require(second)
        for await _ in nextStarted { break }
        releaseFirst.finish()
        for await retiredOwns in firstEnded {
            #expect(!retiredOwns)
            break
        }
        #expect(!slot.start { _ in Issue.record("Retired capture cleared a live replacement") })
    }

    @Test func stagingCanBeDiscardedWithoutReplacingExistingArtwork() throws {
        let manager = ResumeFrameFixtureFileManager()
        defer { try? FileManager.default.removeItem(at: manager.root) }
        let previous = try jpeg(.init(red: 0.95, green: 0.2, blue: 0.15, alpha: 1))
        let updated = try jpeg(.init(red: 0.15, green: 0.75, blue: 0.85, alpha: 1))
        let original = try #require(FrameCaptureService.stage(jpegData: previous, mediaId: "series", episodeId: "s2e1", fileManager: manager))
        let path = try #require(original.publish())

        let retired = try #require(FrameCaptureService.stage(jpegData: updated, mediaId: "series", episodeId: "s2e1", fileManager: manager))
        #expect(FrameCaptureService.storedFrame(from: path, fileManager: manager)?.jpegData() == previous)
        retired.discard()
        #expect(retired.publish() == nil)
        #expect(FrameCaptureService.storedFrame(from: path, fileManager: manager)?.jpegData() == previous)

        let accepted = try #require(FrameCaptureService.stage(jpegData: updated, mediaId: "series", episodeId: "s2e1", fileManager: manager))
        #expect(accepted.publish() == path)
        accepted.discard()
        #expect(FrameCaptureService.storedFrame(from: path, fileManager: manager)?.jpegData() == updated)
    }

    @Test func artworkChecksTheDecodedTimestampInsteadOfTheRequestedTime() async throws {
        let fixture = TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/NativeMedia/NativeFileCaptionPicture.mp4")
        let asset = AVURLAsset(url: fixture)
        try #require(try await asset.loadTracks(withMediaType: .audio).isEmpty)
        let request = CMTime(value: 2_271, timescale: 1_000)
        let first = ResumeFrameDecodeReceipt()
        let ordinary = await FrameCaptureService.captureAVPlayerFrameJPEG(asset: asset, at: request) {
            first.record($0)
            return true
        }
        try #require(ordinary != nil)
        let actual = try #require(first.time)
        try #require(actual.isFinite && abs(actual - request.seconds) > 0.0001)
        let split = (actual + request.seconds) / 2
        let second = ResumeFrameDecodeReceipt()
        let rejected = await FrameCaptureService.captureAVPlayerFrameJPEG(asset: asset, at: request) {
            second.record($0)
            // The requested point is on the allowed side of this boundary.
            // The picture from the generator is not.
            return request.seconds < split ? $0 < split : $0 > split
        }
        #expect(second.time == actual)
        #expect(rejected == nil)
    }

    @Test func renderedPictureMustBeNearTheRequestAndInsideTheEpisode() throws {
        let bounds = PlayerEpisodeChapterBounds(
            coordinate: try #require(EpisodePlaybackCoordinate(season: 2, episode: 2)),
            chapter: .init(id: 2, title: "S02E02", startTime: 16, endTime: 70),
            hasEarlierEpisode: true, followingStart: 70)
        #expect(FrameCaptureService.acceptsRenderedResumeTime(22.96, requested: 23, bounds: bounds))
        #expect(!FrameCaptureService.acceptsRenderedResumeTime(22, requested: 23, bounds: bounds))
        #expect(!FrameCaptureService.acceptsRenderedResumeTime(15.98, requested: 16.04, bounds: bounds))
        #expect(!FrameCaptureService.acceptsRenderedResumeTime(70, requested: 69.98, bounds: bounds))
        #expect(!FrameCaptureService.acceptsRenderedResumeTime(16.03, requested: 15.99, bounds: bounds))
        #expect(!FrameCaptureService.acceptsRenderedResumeTime(.nan, requested: 16, bounds: nil))
        #expect(!FrameCaptureService.acceptsRenderedResumeTime(16, requested: .infinity, bounds: nil))
    }

    @Test func renderedArtworkStaysBoundedAndRejectsBlankFrames() async throws {
        let picture = try renderedSample(showPicture: true)
        let encoded = await Task.detached { FrameCaptureService.encodeRenderedResumeJPEG(picture) }.value
        let jpeg = try #require(encoded)
        let source = try #require(CGImageSourceCreateWithData(jpeg as CFData, nil))
        let decoded = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        #expect(decoded.width == 960 && decoded.height == 540)
        let slate = try renderedSample(showPicture: false)
        let blank = await Task.detached { FrameCaptureService.encodeRenderedResumeJPEG(slate) }.value
        #expect(blank == nil)
    }

    private func renderedSample(showPicture: Bool) throws -> CVReadOnlyPixelBuffer {
        let width = 1920, height = 1080
        var output: CVPixelBuffer?
        try #require(CVPixelBufferCreate(kCFAllocatorDefault, width, height,
            kCVPixelFormatType_32BGRA, nil, &output) == kCVReturnSuccess)
        let buffer = try #require(output)
        try #require(CVPixelBufferLockBaseAddress(buffer, []) == kCVReturnSuccess)
        do {
            defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
            let context = try #require(CGContext(data: CVPixelBufferGetBaseAddress(buffer),
                width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue))
            context.setFillColor(red: 0, green: 0, blue: 0, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            if showPicture {
                context.setFillColor(red: 0.1, green: 0.76, blue: 0.4, alpha: 1)
                context.fill(CGRect(x: 150, y: 150, width: 900, height: 600))
            }
        }
        return CVReadOnlyPixelBuffer(unsafeBuffer: buffer)
    }

    @Test func audioFreeFixtureProducesAStagedJPEG() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let fixture = environment["VPSTUDIO_RESUME_FRAME_FIXTURE"],
              let output = environment["VPSTUDIO_SILENT_PROGRESSIVE_OUTPUT"] else { return }
        let asset = AVURLAsset(url: URL(fileURLWithPath: fixture))
        #expect(try await asset.loadTracks(withMediaType: .audio).isEmpty)
        let frame = try #require(await FrameCaptureService.captureAVPlayerFrameJPEG(asset: asset,
            at: CMTime(seconds: 26.5, preferredTimescale: 600)))
        let later = try #require(await FrameCaptureService.captureAVPlayerFrameJPEG(asset: asset,
            at: CMTime(seconds: 47.5, preferredTimescale: 600)))
        #expect(frame != later)
        let manager = ResumeFrameFixtureFileManager()
        defer { try? FileManager.default.removeItem(at: manager.root) }
        let initial = try #require(FrameCaptureService.stage(jpegData: frame, mediaId: "series", episodeId: "s2e1", fileManager: manager))
        let path = try #require(initial.publish())
        let held = try #require(FrameCaptureService.stage(jpegData: later, mediaId: "series", episodeId: "s2e1", fileManager: manager))
        defer { held.discard() }
        let stored = try #require(FrameCaptureService.storedFrame(from: path, fileManager: manager)?.jpegData())
        #expect(stored == frame)
        let folder = URL(fileURLWithPath: output, isDirectory: true)
        try stored.write(to: folder.appendingPathComponent("published.jpg"))
        try later.write(to: folder.appendingPathComponent("held-unpublished.jpg"))
    }

    private func jpeg(_ color: CGColor) throws -> Data {
        let context = try #require(CGContext(data: nil, width: 96, height: 64, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(color)
        context.fill(CGRect(x: 0, y: 0, width: 96, height: 64))
        context.setFillColor(CGColor(gray: 0.25, alpha: 1))
        context.fill(CGRect(x: 24, y: 16, width: 48, height: 32))
        let image = try #require(context.makeImage())
        return try #require(FrameCaptureService.encodeResumeJPEG(image))
    }
}

private final class ResumeFrameDecodeReceipt: @unchecked Sendable {
    private let lock = NSLock()
    private var decodedTime: TimeInterval?

    var time: TimeInterval? { lock.withLock { decodedTime } }

    func record(_ time: TimeInterval) {
        lock.withLock { decodedTime = time }
    }
}

private final class ResumeFrameFixtureFileManager: FileManager, @unchecked Sendable {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("staged-resume-\(UUID())", isDirectory: true)

    override func urls(for directory: FileManager.SearchPathDirectory, in domainMask: FileManager.SearchPathDomainMask) -> [URL] {
        directory == .cachesDirectory ? [root] : super.urls(for: directory, in: domainMask)
    }
}
