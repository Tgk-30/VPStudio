import Foundation
import AVFoundation
import Testing
import os
@testable import VPStudio

#if os(visionOS)
@MainActor
@Suite("Room scrub preview ownership")
struct RoomScrubPreviewTests {
    @Test func fallbackKeepsClockAndDoesNotAcceptAnOldReleaseOrPicture() async throws {
        let engine = VPPlayerEngine()
        let feedback = engine.immersiveScrubFeedback
        engine.duration = 60
        engine.currentTime = 13
        engine.playbackState = .playing
        let originalRevision = engine.immersiveTimelineRevision
        let contact = feedback.begin(sourceRevision: originalRevision)
        feedback.move(to: 8.4, duration: engine.duration, contact: contact)
        #expect(feedback.presentation(for: originalRevision)?.time == 8.4)
        #expect(feedback.presentation(for: originalRevision)?.image == nil)

        let input = PlayerSeekPreviewInput(local: Self.fixture("ForegroundResumeSilent.mp4"))
        feedback.connect(input, to: contact) // A request can arrive before the source attaches.
        engine.invalidateImmersiveTimeline()
        let newRevision = engine.immersiveTimelineRevision
        let next = feedback.begin(sourceRevision: newRevision)
        feedback.move(to: 20.2, duration: engine.duration, contact: next)
        feedback.end(contact)
        feedback.connect(input, to: contact)
        try await Task.sleep(for: .milliseconds(170))
        #expect(feedback.presentation(for: originalRevision) == nil)
        #expect(feedback.presentation(for: newRevision)?.time == 20.2)
        #expect(feedback.presentation(for: newRevision)?.image == nil)
        #expect(engine.currentTime == 13 && !engine.isPlaybackRequested)
        feedback.end(next)
        #expect(feedback.presentation(for: newRevision) == nil)
    }

    @Test func realBufferedImageFollowsTheContactAndClearsOnUncachedMove() async throws {
        let engine = VPPlayerEngine()
        let feedback = engine.immersiveScrubFeedback
        engine.duration = 8.021
        engine.currentTime = 5
        let fixture = Self.fixture("NativeMediaASSDialogueClock.mkv")
        let media = try NativeMediaVODSession(maximumVideoLookahead: 0, memoryHeadroom: { false }) { _ in
            try NativeMediaFileReader(url: fixture)
        }
        defer { media.stop() }
        _ = try await media.start(preparingSourceTime: 5)
        let generation = media.snapshot.generations
        let revision = engine.immersiveTimelineRevision
        let contact = feedback.begin(sourceRevision: revision)
        feedback.connect(.init(bufferedBy: media), to: contact)
        feedback.move(to: 5.15, duration: engine.duration, contact: contact)
        let deadline = ContinuousClock.now + .seconds(3)
        while feedback.presentation(for: revision)?.image == nil, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        let picture = try #require(feedback.presentation(for: revision)?.image)
        #expect(picture.width == 320 && picture.height == 180)
        feedback.move(to: 5.22, duration: engine.duration, contact: contact)
        #expect(feedback.presentation(for: revision)?.image === picture)
        feedback.move(to: 0.1, duration: engine.duration, contact: contact)
        #expect(feedback.presentation(for: revision)?.time == 0.1)
        #expect(feedback.presentation(for: revision)?.image == nil)
        #expect(media.snapshot.generations == generation)
        #expect(engine.currentTime == 5)
        feedback.end(contact)
        #expect(feedback.presentation(for: revision) == nil)
    }

    private static func fixture(_ name: String) -> URL {
        TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/NativeMedia").appendingPathComponent(name)
    }
}
#endif

/// Covers the scrub-preview thumbnail policy.
///
/// The eligibility rule is the load-bearing one: `AVAssetImageGenerator` opens
/// its own asset reader, so allowing previews on a remote or debrid URL would
/// put a second range connection in competition with live playback — the exact
/// failure `FrameCaptureService` and `captureLastFrameIfDue` already refuse to
/// risk for a Continue Watching tile. Scrubbing asks far more often, so these
/// tests exist to keep that door shut.
@Suite("PlayerSeekPreviewPolicy Eligibility")
struct PlayerSeekPreviewPolicyEligibilityTests {

    private static let localURL = URL(fileURLWithPath: "/tmp/movie.mp4")
    private static let remoteURL = URL(string: "https://cdn.example.com/requestdl?token=abc")!

    @Test("A local, monoscopic title with a known duration is eligible")
    func localMonoIsEligible() {
        #expect(PlayerSeekPreviewPolicy.isEligible(
            streamURL: Self.localURL,
            isMonoscopic: true,
            duration: 3600
        ))
    }

    @Test("Remote streams are never eligible for a separate thumbnail reader")
    func remoteIsNeverEligible() {
        #expect(PlayerSeekPreviewPolicy.isEligible(
            streamURL: Self.remoteURL,
            isMonoscopic: true,
            duration: 3600
        ) == false)
    }

    @Test("Local unusual containers use the isolated thumbnail reader, not the streaming URL")
    func localContainersUseTheirOwnDemuxer() {
        #expect(PlayerSeekPreviewPolicy.localThumbnailContainer(for: URL(fileURLWithPath: "/local/movie.MKV")) == .matroska)
        #expect(PlayerSeekPreviewPolicy.localThumbnailContainer(for: URL(fileURLWithPath: "/local/movie.webm")) == .matroska)
        #expect(PlayerSeekPreviewPolicy.localThumbnailContainer(for: URL(fileURLWithPath: "/local/movie.avi")) == .avi)
        #expect(PlayerSeekPreviewPolicy.localThumbnailContainer(for: Self.localURL) == nil)
        #expect(PlayerSeekPreviewPolicy.localThumbnailContainer(for: URL(string: "https://cdn.example.com/movie.mkv")!) == nil)
    }

    @Test("Stereoscopic titles are excluded")
    func stereoIsExcluded() {
        // A raw side-by-side or over-under frame renders squished, the same
        // reason the Continue Watching capture skips stereo content.
        #expect(PlayerSeekPreviewPolicy.isEligible(
            streamURL: Self.localURL,
            isMonoscopic: false,
            duration: 3600
        ) == false)
    }

    @Test("An unknown duration is excluded")
    func unknownDurationIsExcluded() {
        for duration in [0, -1, TimeInterval.nan, TimeInterval.infinity] {
            #expect(PlayerSeekPreviewPolicy.isEligible(
                streamURL: Self.localURL,
                isMonoscopic: true,
                duration: duration
            ) == false)
        }
    }
}

@Suite("PlayerSeekPreviewPolicy Bucketing")
struct PlayerSeekPreviewPolicyBucketingTests {

    @Test("Times quantise down to the bucket interval")
    func bucketsQuantiseDown() {
        let duration: TimeInterval = 600
        #expect(PlayerSeekPreviewPolicy.bucket(for: 0, duration: duration) == 0)
        #expect(PlayerSeekPreviewPolicy.bucket(for: 4.9, duration: duration) == 0)
        #expect(PlayerSeekPreviewPolicy.bucket(for: 5, duration: duration) == 5)
        #expect(PlayerSeekPreviewPolicy.bucket(for: 9.99, duration: duration) == 5)
        #expect(PlayerSeekPreviewPolicy.bucket(for: 421, duration: duration) == 420)
    }

    @Test("Nearby scrub positions share one bucket, so one frame serves both")
    func nearbyPositionsShareABucket() {
        let duration: TimeInterval = 600
        let a = PlayerSeekPreviewPolicy.bucket(for: 100.2, duration: duration)
        let b = PlayerSeekPreviewPolicy.bucket(for: 103.8, duration: duration)
        #expect(a == b)
    }

    @Test("Bucketing clamps to the title's bounds")
    func bucketsClamp() {
        let duration: TimeInterval = 600
        #expect(PlayerSeekPreviewPolicy.bucket(for: -50, duration: duration) == 0)
        #expect(PlayerSeekPreviewPolicy.bucket(for: 9_999, duration: duration) == 600)
    }

    @Test("An invalid duration or time yields no bucket")
    func bucketsGuardInvalidInput() {
        #expect(PlayerSeekPreviewPolicy.bucket(for: 10, duration: 0) == nil)
        #expect(PlayerSeekPreviewPolicy.bucket(for: 10, duration: .nan) == nil)
        #expect(PlayerSeekPreviewPolicy.bucket(for: .nan, duration: 600) == nil)
    }

    @Test func bufferedBucketsStayInTheRequestedGOP() {
        let interval = 43.875..<45.875
        #expect(PlayerSeekPreviewPolicy.fragmentBucket(for: 44.2, in: interval) == 43.875)
        #expect(PlayerSeekPreviewPolicy.fragmentBucket(for: 44.4, in: interval) == 44.375)
        #expect(PlayerSeekPreviewPolicy.fragmentBucket(for: 45.875, in: interval) == nil)
        #expect(PlayerSeekPreviewPolicy.fragmentBucket(for: .nan, in: interval) == nil)
    }
}

@Suite("PlayerSeekPreviewPolicy Cache Eviction")
struct PlayerSeekPreviewPolicyEvictionTests {

    @Test("Nothing is evicted below the limit")
    func noEvictionBelowLimit() {
        let cached: [TimeInterval] = [0, 5, 10]
        #expect(PlayerSeekPreviewPolicy.bucketsToEvict(
            cached: cached,
            around: 5,
            limit: 10
        ).isEmpty)
    }

    @Test("Eviction drops the buckets furthest from the current position")
    func evictsFurthestFirst() {
        // Distance-based, not least-recently-used: while scrubbing, the frames
        // worth keeping are the ones near where the user is now.
        let cached: [TimeInterval] = [0, 100, 200, 300, 400]
        let evicted = PlayerSeekPreviewPolicy.bucketsToEvict(
            cached: cached,
            around: 300,
            limit: 3
        )
        #expect(Set(evicted) == Set([0, 100]))
    }

    @Test("Eviction keeps the cache at exactly the limit")
    func evictionRespectsLimit() {
        let cached: [TimeInterval] = Array(stride(from: 0, to: 500, by: 5))
        let evicted = PlayerSeekPreviewPolicy.bucketsToEvict(
            cached: cached,
            around: 250,
            limit: PlayerSeekPreviewPolicy.maxCachedFrames
        )
        #expect(cached.count - evicted.count == PlayerSeekPreviewPolicy.maxCachedFrames)
    }

    @Test("Ties evict deterministically")
    func tiesAreDeterministic() {
        // 200 and 400 are equidistant from 300; the ordering must not depend on
        // dictionary iteration order or the eviction set would flap.
        let cached: [TimeInterval] = [200, 300, 400]
        let first = PlayerSeekPreviewPolicy.bucketsToEvict(cached: cached, around: 300, limit: 2)
        let second = PlayerSeekPreviewPolicy.bucketsToEvict(cached: cached.reversed(), around: 300, limit: 2)
        #expect(first == second)
    }
}

@Suite("PlayerSeekPreviewPolicy Generation Settings")
struct PlayerSeekPreviewPolicyGenerationTests {

    @Test("Preview frames stay small enough to decode without stalling the drag")
    func targetWidthIsModest() {
        #expect(PlayerSeekPreviewPolicy.targetWidth > 0)
        // Comfortably below the Continue Watching capture width — a scrub
        // preview is rendered at roughly a fifth of the window.
        #expect(PlayerSeekPreviewPolicy.targetWidth <= 480)
    }

    @Test("Seek tolerance is loose enough to serve a nearby keyframe")
    func seekToleranceIsLoose() {
        // Zero tolerance forces a decode forward to an exact frame, which is the
        // difference between an instant preview and a visible stall.
        #expect(PlayerSeekPreviewPolicy.seekToleranceSeconds > 0)
        #expect(PlayerSeekPreviewPolicy.seekToleranceSeconds <= PlayerSeekPreviewPolicy.bucketInterval)
    }

    @Test("The cache stays bounded")
    func cacheIsBounded() {
        #expect(PlayerSeekPreviewPolicy.maxCachedFrames > 0)
        #expect(PlayerSeekPreviewPolicy.maxCachedFrames <= 64)
    }

    @Test("The settle interval is short enough to feel immediate")
    func settleIntervalIsShort() {
        #expect(PlayerSeekPreviewPolicy.settleInterval <= .milliseconds(250))
        #expect(PlayerSeekPreviewPolicy.settleInterval > .zero)
    }
}

@Suite("Player scrub preview request ownership")
struct PlayerSeekPreviewRequestTests {
    private actor HeldDecode {
        private var releaseFirst: CheckedContinuation<Void, Never>?
        private var released = false
        private(set) var calls: [TimeInterval] = []
        private(set) var cancelled = false
        private(set) var concurrentCalls = 0
        private(set) var peakCalls = 0

        func decode(_ bucket: TimeInterval) async -> Data? {
            calls.append(bucket)
            let ordinal = calls.count
            concurrentCalls += 1
            peakCalls = max(peakCalls, concurrentCalls)
            defer { concurrentCalls -= 1 }
            if ordinal == 1, !released {
                await withTaskCancellationHandler {
                    await withCheckedContinuation { releaseFirst = $0 }
                } onCancel: {
                    Task { await self.markCancelled() }
                }
            }
            // Simulate a decoder that can still finish with bytes after
            // cancellation. Its result must not displace the replacement.
            return Data([UInt8(ordinal)])
        }

        var isHolding: Bool { releaseFirst != nil }

        func release() {
            released = true
            releaseFirst?.resume()
            releaseFirst = nil
        }

        private func markCancelled() { cancelled = true }
    }

    @Test(arguments: [5.0, 15.0])
    func replacementWaitsForRetiredDecodeThenProducesItsOwnFrame(bucket: TimeInterval) async {
        let decoder = HeldDecode()
        let asset = AVURLAsset(url: URL(fileURLWithPath: "/unused/scrub-preview-fixture.mp4"))
        let provider = PlayerSeekPreviewProvider(asset: asset, decode: { await decoder.decode($0) })
        let first = Task { await provider.frame(at: 5) }
        let didStart = await waitUntil { await decoder.isHolding }
        #expect(didStart)
        guard didStart else {
            first.cancel()
            await decoder.release()
            return
        }
        let replacement = Task { await provider.frame(at: bucket) }
        // Keep the first decode held until the real provider has processed
        // its replacement request and signalled cancellation.
        let didCancel = await waitUntil { await decoder.cancelled }
        #expect(didCancel)
        #expect(await decoder.calls == [5])
        #expect(await provider.cachedFrame(at: 5) == nil)
        await decoder.release()
        #expect(await first.value == nil)
        #expect(await replacement.value == Data([2]))
        #expect(await provider.frame(at: bucket) == Data([2]))
        #expect(await decoder.calls == [5, bucket])
        #expect(await decoder.peakCalls == 1)
        if bucket != 5 { #expect(await provider.cachedFrame(at: 5) == nil) }
    }

    @Test(arguments: ["ForegroundResumeSilent.mp4", "NativeMediaProducer.mkv", "NativeManagedIndexedAVI.avi"])
    func realLocalFramesStillDecodeAndCache(fileName: String) async throws {
        let url = TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/NativeMedia").appendingPathComponent(fileName)
        let provider = PlayerSeekPreviewProvider(asset: AVURLAsset(url: url))
        let data = try #require(await provider.frame(at: 0))
        #expect(data.starts(with: [0xff, 0xd8]))
        #expect(data.count > 512)
        #expect(await provider.cachedFrame(at: 0) == data)
    }

    @Test func remotePreviewNeverStartsWork() async throws {
        let url = try #require(URL(string: "https://example.test/media.mp4"))
        let provider = PlayerSeekPreviewProvider(asset: AVURLAsset(url: url), decode: { _ in
            Issue.record("A remote scrub preview must not start decoding")
            return nil
        })
        #expect(await provider.frame(at: 5) == nil)
    }

    @Test(arguments: ["NativeMediaASSDialogueClock.mkv", "NativeMediaClosedHEVCClock.mkv"])
    func bufferedNativePreviewDoesNotReadOrGenerateMissingSegments(fileName: String) async throws {
        let fixture = TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/NativeMedia").appendingPathComponent(fileName)
        let isHEVC = fileName == "NativeMediaClosedHEVCClock.mkv"
        let readerCount = OSAllocatedUnfairLock(initialState: 0)
        let session = try NativeMediaVODSession(maximumVideoLookahead: 0, memoryHeadroom: { false }) { _ in
            readerCount.withLock { $0 += 1 }
            return try NativeMediaFileReader(url: fixture)
        }
        defer { session.stop() }
        let provider = PlayerSeekPreviewProvider(bufferedBy: session)
        #expect(session.scrubPreviewBucket(at: 5) == nil)
        #expect(await provider.frame(at: 5) == nil)
        #expect(readerCount.withLock { $0 } == 0)

        _ = try await session.start(preparingSourceTime: 5)
        let ready = session.snapshot
        let opened = readerCount.withLock { $0 }
        let warm = try #require(session.scrubPreviewBucket(at: 5.15))
        let cold = try #require(session.scrubPreviewBucket(at: 0))
        #expect(session.cachedScrubFragment(at: cold) == nil)
        #expect(await provider.frame(at: cold) == nil)
        let jpeg = try #require(await provider.frame(at: warm))
        #expect(jpeg.starts(with: [0xff, 0xd8]) && jpeg.count > 512)
        #expect(await provider.cachedFrame(at: warm) == jpeg)
        #expect(readerCount.withLock { $0 } == opened)
        #expect(session.snapshot.generations == ready.generations)
        #expect(session.snapshot.cacheBytes == ready.cacheBytes)
        #expect(session.snapshot.lastGenerationUptime == ready.lastGenerationUptime)
        #expect(session.snapshot.activeJobs == 0)
        let end = isHEVC ? 80.021 : 8.021
        #expect(session.scrubPreviewBucket(at: end).map { $0 < end } == true)
        await session.shutdown()
        #expect(session.scrubPreviewBucket(at: warm) == nil)
        #expect(session.cachedScrubFragment(at: warm) == nil)
    }

    private func waitUntil(_ ready: () async -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(2)
        while ContinuousClock.now < deadline {
            if await ready() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return false
    }
}
