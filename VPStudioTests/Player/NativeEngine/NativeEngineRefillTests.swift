import AVFoundation
import Foundation
import Libavcodec
import Libavutil
import Testing
@testable import VPStudio

@Suite("Native engine seek and refill", .serialized)
@MainActor
struct NativeEngineRefillTests {
    @Test(arguments: [false, true])
    func aNonKeyframeStartNeverPresentsAPrerollPicture(autoplay: Bool) async throws {
        let player = NativeEnginePlayer(muted: true)
        let view = try ContainerFixtures.mount(player.displayLayer)
        defer { player.close(); view.removeFromSuperview() }
        await player.open(try await ContainerFixtures.open("NativeSeekM2TS.m2ts"), at: 6.7, autoplay: autoplay)
        try #require(await NativeEngineFixtures.wait(10) {
            player.firstVisibleTime != nil && player.videoRenderer.displayedPixelBuffer() != nil
                && player.state == (autoplay ? .playing : .paused)
        }, "\(player.diagnostics)")
        let first = try #require(player.firstVisibleTime)
        let picture = try #require(player.videoRenderer.displayedPixelBuffer().flatMap(ContainerFixtures.frameNumber))
        #expect(abs(first - 6.8) < 0.01, "First visible PTS: \(first)")
        if autoplay {
            #expect(picture >= 34)
            #expect(await NativeEngineFixtures.wait(5) { player.currentTime > 7 })
        } else {
            #expect(picture == 34 && abs(player.currentTime - 6.7) < 0.001)
        }
    }

    // MP4 normally goes straight to the compressed renderer. Annex B
    // normally goes through the FFmpeg decoder with VideoToolbox enabled.
    @Test(arguments: ["NativeMediaRotated.mp4", "NativeSeekDiscontinuous.ts"])
    func disablingHardwareSelectsSoftwareAndProducesPictures(_ file: String) async throws {
        let player = NativeEnginePlayer(muted: true)
        defer { player.close() }
        player.hardwareDecodingEnabled = false
        await player.open(try await ContainerFixtures.open(file), autoplay: false)
        let info = try #require(player.info)
        #expect(info.decodesVideo && !info.hardwareDecode)
        #expect(await NativeEngineFixtures.wait(5) { player.state == .paused && player.firstVisibleTime != nil })
    }

    /// Stop at 8 s: the last picture ends at 4 s and audio is still
    /// available. The next video packet (12 s) is behind the gate.
    private final class PictureGap: NativeMediaByteReader, @unchecked Sendable {
        private let local: NativeMediaFileReader
        private let release = DispatchSemaphore(value: 0)
        private let lock = NSLock()
        private var armed = false, blocked = false
        init(_ local: NativeMediaFileReader) { self.local = local }
        var waiting: Bool { lock.withLock { blocked } }
        func arm() { lock.withLock { armed = true } }
        func resume() { release.signal() }
        func cancel() { resume(); local.cancel() }
        func size() throws -> Int64 { try local.size() }
        func seek(to offset: Int64, relativeTo origin: Int32) throws -> Int64 { try local.seek(to: offset, relativeTo: origin) }
        func read(into buffer: UnsafeMutablePointer<UInt8>, count: Int) throws -> Int {
            if lock.withLock({ armed }), try local.seek(to: 0, relativeTo: SEEK_CUR) >= 256_000 {
                lock.withLock { blocked = true; armed = false }
                _ = release.wait(timeout: .now() + 10)
                lock.withLock { blocked = false }
            }
            return try local.read(into: buffer, count: count)
        }
    }

    @Test func exhaustedPicturesHoldEvenWhenSoundIsAhead() async throws {
        let reader = try PictureGap(NativeMediaFileReader(url: ContainerFixtures.url("NativeStallAV.mkv")))
        let input = try await Task.detached { try NativeMediaInput(reader: reader) }.value
        reader.arm()
        let player = NativeEnginePlayer(muted: true)
        let view = try ContainerFixtures.mount(player.displayLayer)
        defer { player.close(); view.removeFromSuperview() }
        player.setRate(2)
        await player.open(input)
        try #require(await NativeEngineFixtures.wait(8) { reader.waiting && player.state == .playing }, "\(player.diagnostics)")
        try #require(await NativeEngineFixtures.wait(5) { player.currentTime >= 3.9 })
        try await Task.sleep(for: .milliseconds(300))
        print("[video gap] lead=\(player.audioLead) \(player.diagnostics)")
        #expect(reader.waiting && player.audioLead > 0.3)
        #expect(player.state == .buffering && player.currentTime < 4.4)
        reader.resume()
        #expect(await NativeEngineFixtures.wait(5) { player.state == .playing && player.currentTime > 5 })
    }

    /// The same two minutes as a single TS and as an HLS playlist. Audio
    /// supplies the clock during subtitle preroll, so video is discarded.
    @Test(arguments: [false, true])
    func aLooseTimelineSkipDoesNotScanTheInterveningMinute(hls: Bool) async throws {
        var resources = ["/seek.m3u8": try Data(contentsOf: ContainerFixtures.url("NativeSeekLoose/seek.m3u8"))]
        var movie = Data()
        for index in 0..<12 {
            let part = try Data(contentsOf: ContainerFixtures.url("NativeSeekLoose/part\(index).ts"))
            resources["/part\(index).ts"] = part
            movie.append(part)
        }
        resources["/movie.ts"] = movie
        let server = try NativeMediaMultiFixtureServer(resources: resources)
        defer { server.stop() }
        let name = hls ? "seek.m3u8" : "movie.ts"
        let url = try server.start().appendingPathComponent(name)
        let stream = Fixtures.stream(url: url.absoluteString, codec: .h264, fileName: name).markingTrustedConfiguredServerURL()
        let pin = NativeMediaHTTPRangeReader.RepresentationPin()
        let input = try await Task.detached {
            if hls { return try NativeEngineSource.open(stream) }
            let reader = try NativeMediaHTTPRangeReader(stream: stream, chunkBytes: 4096, representationPin: pin)
            return try NativeMediaInput(reader: reader, container: .mpegts)
        }.value
        let pipeline = NativeEnginePipeline(input: input, limits: .init(audioSeconds: 1, videoSecondsAhead: 1))
        defer { pipeline.stop() }
        let info = try await Task.detached { try pipeline.open() }.value
        try #require(info.selectedAudio != nil && !info.subtitles.isEmpty)
        pipeline.setSubtitlesShown(true)
        pipeline.start(at: 0)
        try #require(await NativeEngineFixtures.wait(6) { (pipeline.bufferedUntil ?? 0) >= 1 })
        pin.removeCachedBytes()
        let before = server.requestedPaths.count
        let ranges = server.timedRanges.count
        pipeline.seek(to: 105)
        pipeline.setPlayhead(105)
        let arrived = await NativeEngineFixtures.wait(10) { (pipeline.bufferedUntil ?? 0) >= 105 }
        let paths = server.requestedPaths.dropFirst(before)
        let offsets = server.timedRanges.dropFirst(ranges).compactMap {
            $0.range.split(separator: "=").last?.split(separator: "-").first.flatMap { Int($0) }
        }
        print("[loose seek] hls=\(hls) requests=\(paths.count) passes=\(pipeline.lastSeekPasses) preroll=\(pipeline.prerollCount) offsets=\(offsets)")
        // An opened playlist finds its lines beside the film; this transport input was made by hand, with no other way in.
        #expect(arrived && pipeline.prerollCount == (hls ? 0 : 1))
        if hls {
            #expect(!paths.contains { ["/part4.ts", "/part5.ts", "/part6.ts"].contains($0) })
        } else {
            // A scan to 105 s would cross more than 100 consecutive ranges.
            #expect(offsets.count < 75)
            #expect(offsets.filter { (movie.count / 4...movie.count / 2).contains($0) }.count < 10)
        }
    }

    @Test func aRetainedDisplaySurfaceChangesExactlyWhenThePictureChanges() async throws {
        let player = NativeEnginePlayer(muted: true)
        let view = try ContainerFixtures.mount(player.displayLayer)
        defer { player.close(); view.removeFromSuperview() }
        player.setRate(3)
        await player.open(try await ContainerFixtures.open("NativeSeekDiscontinuous.ts"))
        try #require(await NativeEngineFixtures.wait(5) { player.state == .playing && player.videoRenderer.displayedPixelBuffer() != nil })
        var probe = DisplayedPictureProbe()
        var lastFrame: Double?
        var changes = 0, repeats = 0, missed = 0, falseChanges = 0
        let until = ContinuousClock.now + .seconds(3)
        while ContinuousClock.now < until {
            if let picture = player.videoRenderer.displayedPixelBuffer(), let frame = ContainerFixtures.frameNumber(picture) {
                let changed = probe.poll(picture)
                if frame == lastFrame {
                    repeats += 1
                    if changed { falseChanges += 1 }
                } else {
                    changes += 1
                    if !changed { missed += 1 }
                }
                lastFrame = frame
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        print("[display probe] changes=\(changes) repeats=\(repeats) missed=\(missed) false=\(falseChanges)")
        #expect(changes > 10 && repeats > 10)
        #expect(missed == 0 && falseChanges == 0)
    }

    @Test func aSeekIntoAvailableDataClearsAnEarlierReadFailure() async throws {
        let media = try Data(contentsOf: NativeEngineFixtures.url("PGSTrackSwitch.mkv"))
        let server = try NativeMediaRangeFixtureServer(media: Data(media.prefix(media.count * 2 / 5)))
        defer { server.stop() }
        let stream = Fixtures.stream(url: try server.start().absoluteString, codec: .h264, fileName: "Movie.mkv")
            .markingTrustedConfiguredServerURL()
        let input = try await NativeEngineSource.openTask(stream).value
        let pipeline = NativeEnginePipeline(input: input, limits: .init(videoSecondsAhead: 3))
        defer { pipeline.stop() }
        _ = try await Task.detached { try pipeline.open() }.value
        pipeline.setPlayhead(60)
        pipeline.start(at: 0)
        try #require(await NativeEngineFixtures.wait(8) { pipeline.currentFailure != nil && pipeline.video.level.ended })
        pipeline.setPlayhead(1)
        pipeline.seek(to: 1)
        try #require(await NativeEngineFixtures.wait(5) { pipeline.video.level.count > 0 && !pipeline.video.level.ended })
        #expect(pipeline.currentFailure == nil)
    }

    /// A provider link that is withdrawn for good, as a dropped connection leaves it.
    private final class WithdrawnLink: NativeMediaByteReader, @unchecked Sendable {
        private let local: NativeMediaFileReader
        private let lock = NSLock()
        private var withdrawn = false
        init(_ local: NativeMediaFileReader) { self.local = local }
        func withdraw() { lock.withLock { withdrawn = true } }
        func cancel() { local.cancel() }
        func size() throws -> Int64 { try local.size() }
        func seek(to offset: Int64, relativeTo origin: Int32) throws -> Int64 { try local.seek(to: offset, relativeTo: origin) }
        func read(into buffer: UnsafeMutablePointer<UInt8>, count: Int) throws -> Int {
            if lock.withLock({ withdrawn }) { throw NativeMediaHTTPRangeReader.Failure.linkUnavailable }
            return try local.read(into: buffer, count: count)
        }
    }

    /// A film without sound plays on from what it has read, then goes back
    /// (A-B, or by hand). The player shows the loss once the queue has ended
    /// empty, so that must not wait for the 25 second no-progress limit.
    @Test func aSeekBackAfterTheLinkIsGoneEndsTheWaitAtOnce() async throws {
        let reader = try WithdrawnLink(NativeMediaFileReader(url: NativeEngineFixtures.url("NativeRemoteDropVideoOnly.mkv")))
        let input = try await Task.detached { try NativeMediaInput(reader: reader) }.value
        let pipeline = NativeEnginePipeline(input: input, limits: .init(videoSecondsAhead: 5))
        defer { pipeline.stop() }
        let info = try await Task.detached { try pipeline.open() }.value
        try #require(info.selectedAudio == nil)
        pipeline.setPlayhead(20)
        pipeline.start(at: 0)
        try #require(await NativeEngineFixtures.wait(8) { (pipeline.videoSecondsAheadOfPlayhead ?? 0) >= 5 })
        reader.withdraw()
        pipeline.setPlayhead(24)
        try #require(await NativeEngineFixtures.wait(8) { pipeline.currentFailure != nil && pipeline.video.level.ended })
        // The order of NativeEnginePlayer.seek.
        pipeline.seek(to: 10)
        pipeline.setPlayhead(10)
        // Nor for further tries, which a failed source refuses: they took 1.8 seconds.
        #expect(await NativeEngineFixtures.wait(1) { pipeline.currentFailure != nil && pipeline.video.isDrained })
    }

    /// Once held, a read waits until it is cancelled, as one on a silent connection does.
    private final class HeldReads: NativeMediaByteReader, @unchecked Sendable {
        private let local: NativeMediaFileReader
        private let condition = NSCondition()
        private var held = false, waiting = false, cancelled = false
        init(_ local: NativeMediaFileReader) { self.local = local }
        var isWaiting: Bool { condition.withLock { waiting } }
        func hold() { condition.withLock { held = true } }
        func cancel() { condition.withLock { cancelled = true; condition.broadcast() }; local.cancel() }
        func size() throws -> Int64 { try local.size() }
        func seek(to offset: Int64, relativeTo origin: Int32) throws -> Int64 { try local.seek(to: offset, relativeTo: origin) }
        func read(into buffer: UnsafeMutablePointer<UInt8>, count: Int) throws -> Int {
            condition.withLock {
                waiting = held
                while held, !cancelled { condition.wait() }
            }
            return try local.read(into: buffer, count: count)
        }
    }

    /// Closing the film cancels its read. A failure noted for that would
    /// replace the reason for the stop, such as a protected disc.
    @Test func aReadCancelledByAStopIsNotAFailure() async throws {
        let reader = try HeldReads(NativeMediaFileReader(url: NativeEngineFixtures.url("ForegroundResumeSilent.mp4")))
        let input = try await Task.detached { try NativeMediaInput(reader: reader, container: .isoBaseMedia) }.value
        let pipeline = NativeEnginePipeline(input: input, limits: .init(videoSecondsAhead: 2))
        defer { pipeline.stop() }
        _ = try await Task.detached { try pipeline.open() }.value
        pipeline.setPlayhead(0)
        pipeline.start(at: 0)
        try #require(await NativeEngineFixtures.wait(5) { (pipeline.videoSecondsAheadOfPlayhead ?? 0) >= 2 })
        reader.hold()
        pipeline.setPlayhead(20)
        pipeline.consumed()
        try #require(await NativeEngineFixtures.wait(5) { reader.isWaiting })
        pipeline.stop()
        // The worker marks the end after it has dealt with the cancelled read.
        try #require(await NativeEngineFixtures.wait(5) { pipeline.video.level.ended })
        #expect(pipeline.currentFailure == nil)
    }

    /// Refuses the next few seeks without the source itself failing: the demuxer gets an error it can get past.
    private final class RefusedSeeks: NativeMediaByteReader, @unchecked Sendable {
        private let local: NativeMediaFileReader
        private let lock = NSLock()
        private var left = 0
        init(_ local: NativeMediaFileReader) { self.local = local }
        var remaining: Int { lock.withLock { left } }
        func refuse(_ count: Int) { lock.withLock { left = count } }
        func cancel() { local.cancel() }
        func size() throws -> Int64 { try local.size() }
        func read(into buffer: UnsafeMutablePointer<UInt8>, count: Int) throws -> Int { try local.read(into: buffer, count: count) }
        func seek(to offset: Int64, relativeTo origin: Int32) throws -> Int64 {
            let refused = lock.withLock { () -> Bool in
                guard left > 0 else { return false }
                left -= 1
                return true
            }
            if refused { throw NativeMediaFileReader.Failure.invalidSeek }
            return try local.seek(to: offset, relativeTo: origin)
        }
    }

    @Test func aDemuxerErrorStillGetsItsTries() async throws {
        let reader = try RefusedSeeks(NativeMediaFileReader(url: NativeEngineFixtures.url("ForegroundResumeSilent.mp4")))
        let input = try await Task.detached { try NativeMediaInput(reader: reader, container: .isoBaseMedia) }.value
        let pipeline = NativeEnginePipeline(input: input, limits: .init(videoSecondsAhead: 2))
        defer { pipeline.stop() }
        _ = try await Task.detached { try pipeline.open() }.value
        pipeline.setPlayhead(0)
        pipeline.start(at: 0)
        try #require(await NativeEngineFixtures.wait(5) { (pipeline.videoSecondsAheadOfPlayhead ?? 0) >= 2 })
        reader.refuse(3)
        pipeline.seek(to: 30)
        pipeline.setPlayhead(30)
        #expect(await NativeEngineFixtures.wait(5) { (pipeline.videoBufferedUntil ?? 0) >= 30 })
        #expect(reader.remaining == 0 && pipeline.currentFailure == nil && !pipeline.video.level.ended)
    }

    /// No dependence on how quickly the simulator composites the transient P49:
    /// it must be decoded, but B47 must be the first displayable sample.
    @Test func aPausedSeekDecodesItsFutureReferenceWithoutShowingItFirst() async throws {
        let url = try ContainerFixtures.url("NativeSeekHLS/seekFrag.m3u8")
        let player = NativeEnginePlayer(muted: true)
        let view = try ContainerFixtures.mount(player.displayLayer)
        defer { player.close(); view.removeFromSuperview() }
        await player.open(try await NativeEngineSource.openTask(.nativeLocal(url)).value, autoplay: false)
        try #require(await NativeEngineFixtures.wait(5) { player.state == .paused && player.videoRenderer.displayedPixelBuffer() != nil })
        let before = player.videoRenderer.displayedPixelBuffer()
        player.seek(to: 9.3)
        let frame = await ContainerFixtures.firstNewPicture(player, after: before)
        #expect(frame == 47)
        let first = try #require(player.firstVisibleTime)
        #expect(abs(first - 9.4) < 0.001, "First visible PTS: \(first)")
    }

    @Test func forwardSeekPrimesThePumpAtTheHeldTarget() async throws {
        let player = NativeEnginePlayer(muted: true)
        defer { player.close() }
        await player.open(try await NativeEngineFixtures.input("NativeSeekSixMinutesSilent.mkv"), autoplay: false)
        try #require(await NativeEngineFixtures.wait(5) { player.state == .paused })
        player.seek(to: 120)
        try #require(await NativeEngineFixtures.wait(5) { player.state == .paused && player.audioLead >= 1 })
        #expect(player.synchronizer.currentTime().seconds < 1)
        #expect(abs(player.audioPumpLead - player.audioLead) < 0.05)
        player.play()
        try #require(await NativeEngineFixtures.wait(5) { player.currentTime > 120.25 })
        #expect(abs(player.audioPumpLead - player.audioLead) < 0.05)
    }

    /// Hold the real flush completion until both feeds have had time to run.
    private final class Flush: @unchecked Sendable {
        private let lock = NSLock()
        private var done: (@Sendable () -> Void)?
        func hold(_ renderer: AVSampleBufferVideoRenderer, _ completion: @escaping @Sendable () -> Void) {
            renderer.flush(removingDisplayedImage: false) { self.lock.withLock { self.done = completion } }
        }
        var pending: Bool { lock.withLock { done != nil } }
        func release() {
            let action = lock.withLock { defer { done = nil }; return done }
            action?()
        }
    }

    enum Restart: Sendable { case switchTrack, fallback, seek }

    @Test(arguments: [Restart.switchTrack, .fallback, .seek])
    func noFeedBeforeARealFlushCompletion(_ restart: Restart) async throws {
        let player = NativeEnginePlayer(muted: true)
        defer { player.close() }
        await player.open(try await ContainerFixtures.open("NativeContainerTS.ts"), autoplay: false)
        try #require(await NativeEngineFixtures.wait(5) { player.state == .paused })
        let flush = Flush()
        player.flushVideo = flush.hold
        switch restart {
        case .switchTrack:
            let second = try #require(player.info?.audioTracks.last)
            player.selectAudioTrack(second.index)
        case .fallback:
            // Use a silent track to exercise the renderer rejection path.
            // The E-AC-3 bitstream itself is covered offline.
            player.fallbackToDecodedAudio()
        case .seek:
            player.seek(to: 8)
        }
        try #require(await NativeEngineFixtures.wait(3) { flush.pending })
        try await Task.sleep(for: .milliseconds(restart == .seek ? 650 : 200))
        #expect(player.state == .buffering)
        #expect(player.firstAudioTime == nil && player.firstVisibleTime == nil)
        flush.release()
        #expect(await NativeEngineFixtures.wait(5) {
            player.state == .paused && player.firstAudioTime != nil && player.firstVisibleTime != nil
        }, "\(player.diagnostics)")
    }

    @Test func anAbandonedFlushFailsAndALateReplyCannotRestartIt() async throws {
        let player = NativeEnginePlayer(muted: true)
        defer { player.close() }
        await player.open(try await ContainerFixtures.open("NativeSeekDiscontinuous.ts"), autoplay: false)
        try #require(await NativeEngineFixtures.wait(5) { player.state == .paused })
        let flush = Flush()
        player.flushVideo = flush.hold
        player.noProgressTimeout = 1
        player.seek(to: 8)
        try #require(await NativeEngineFixtures.wait(3) { flush.pending })
        let timedOut = await NativeEngineFixtures.wait(3) { player.state == .failed("The stream stopped responding.") }
        #expect(timedOut)
        flush.release()
        try await Task.sleep(for: .milliseconds(200))
        #expect(player.firstVisibleTime == nil && player.synchronizer.rate == 0)
    }

    @Test func pauseDuringBufferingDoesNotBypassPreroll() async throws {
        let body = try Data(contentsOf: ContainerFixtures.url("NativeSeekSixMinutesSilent.mkv"))
        let server = try NativeMediaMultiFixtureServer(resources: ["/movie.mkv": body])
        defer { server.stop() }
        let url = try server.start().appendingPathComponent("movie.mkv")
        let stream = Fixtures.stream(url: url.absoluteString, fileName: "movie.mkv").markingTrustedConfiguredServerURL()
        let input = try await Task.detached { try NativeEngineSource.open(stream, networkChunkBytes: 65_536) }.value
        let player = NativeEnginePlayer(muted: true)
        let view = try ContainerFixtures.mount(player.displayLayer)
        defer { player.close(); view.removeFromSuperview() }
        await player.open(input)
        try #require(await NativeEngineFixtures.wait(10) { player.state == .playing })
        let count = server.timedRanges.count
        server.setStall(fromRequest: count + 1, seconds: 2)
        player.seek(to: 250)
        player.pause()
        try #require(await NativeEngineFixtures.wait(3) { server.timedRanges.count > count })
        try await Task.sleep(for: .milliseconds(250))
        server.clearStall()
        player.play()
        #expect(player.state == .buffering && player.synchronizer.rate == 0)
        #expect(await NativeEngineFixtures.wait(15) { player.state == .playing && player.currentTime > 250.2 }, "\(player.diagnostics)")
    }

    @Test(arguments: [false, true])
    func aVideoOnlyHoldWaitsForFreshPicturesOrTimesOut(recovers: Bool) async throws {
        let body = try Data(contentsOf: ContainerFixtures.url("NativeStallVideo.mkv"))
        let server = try NativeMediaMultiFixtureServer(resources: ["/movie.mkv": body])
        defer { server.stop() }
        let url = try server.start().appendingPathComponent("movie.mkv")
        let stream = Fixtures.stream(url: url.absoluteString, fileName: "movie.mkv").markingTrustedConfiguredServerURL()
        let input = try await Task.detached { try NativeEngineSource.open(stream, networkChunkBytes: 16_384) }.value
        let player = NativeEnginePlayer(muted: true)
        let view = try ContainerFixtures.mount(player.displayLayer)
        defer { player.close(); view.removeFromSuperview() }
        player.noProgressTimeout = recovers ? 10 : 1
        player.setRate(3)
        await player.open(input, limits: .init(videoSecondsAhead: 1))
        try #require(await NativeEngineFixtures.wait(5) { player.state == .playing })
        let count = server.timedRanges.count
        server.setStall(fromRequest: count + 1, seconds: recovers ? 4 : 15)
        try #require(await NativeEngineFixtures.wait(6) { player.state == .buffering && server.timedRanges.count > count },
                     "\(player.diagnostics)")
        server.clearStall()
        let held = player.currentTime
        let bounced = await NativeEngineFixtures.wait(0.4) { player.state == .playing }
        #expect(!bounced && player.synchronizer.rate == 0, "\(player.diagnostics)")
        if recovers {
            #expect(await NativeEngineFixtures.wait(7) { player.state == .playing && player.currentTime > held + 0.25 })
        } else {
            #expect(await NativeEngineFixtures.wait(3) { player.state == .failed("The stream stopped responding.") },
                    "\(player.diagnostics)")
        }
    }

    // MARK: Stops on a link slower than the film

    /// One stop on a link that brings film in whole pieces at `speed` times its playing speed, in real seconds.
    /// The end of a piece reaches the demuxer over two looks at the clock.
    private func length(_ stall: inout NativeEnginePlayer.Stall, film: Double, speed: Double, piece: Double = 3.35,
                        arrivedBefore: Double = 0.3) -> Double {
        stall.begin(film: film, forWantOfFilm: true, at: 100)
        for step in 0..<4_000 {
            let time = Double(step) * 0.05, pieces = arrivedBefore + time * speed / piece
            let half = pieces - pieces.rounded(.down) < 0.05 * speed / piece && pieces >= 1
            let read = max(0, pieces.rounded(.down) - (half ? 0.5 : 0)) * piece
            if stall.isOver(sound: read, picture: read, readTo: film + read, resting: false, rate: 1, at: 100 + time) { return time }
        }
        return .infinity
    }

    @Test func onlyARepeatedStopWaitsForTenSeconds() {
        var stall = NativeEnginePlayer.Stall()
        let first = length(&stall, film: 20, speed: 0.8)
        #expect(first < 3.2 && !stall.isRepeated, "the piece on its way: \(first)")
        let second = length(&stall, film: 23, speed: 0.8)
        #expect(second > 10 && second < 12 && stall.isRepeated, "two more pieces: \(second)")
        let slow = length(&stall, film: 60, speed: 0.5)
        #expect(slow > 11.9 && slow < 12.1, "never longer: \(slow)")
        let fast = length(&stall, film: 90, speed: 2)
        #expect(fast < 3.2, "one more piece shows a fast link: \(fast)")
        let barely = length(&stall, film: 120, speed: 1.2)
        #expect(barely > 5, "this one is not: \(barely)")
        let rested = length(&stall, film: 421, speed: 0.8)
        #expect(rested < 3.2 && !stall.isRepeated, "five minutes without a stop: \(rested)")
        let soon = length(&stall, film: 720, speed: 0.8)
        #expect(soon > 10 && stall.isRepeated, "not quite five: \(soon)")
    }

    @Test func aStopEndsWhenNothingMoreIsRead() {
        func over(sound: Double, picture: Double, resting: Bool, after seconds: TimeInterval = 1) -> Bool {
            var stall = NativeEnginePlayer.Stall()
            for film in [5.0, 8] { stall.begin(film: film, forWantOfFilm: true, at: 0) }
            return stall.isOver(sound: sound, picture: picture, readTo: 15, resting: resting, rate: 1, at: seconds)
        }
        #expect(!over(sound: 7, picture: 7, resting: false))
        #expect(over(sound: 7, picture: 7, resting: true))
        #expect(over(sound: 0.6, picture: 0.6, resting: true), "a decoder that keeps few pictures")
        #expect(!over(sound: 0.4, picture: 0.4, resting: true))
        #expect(!over(sound: 0, picture: 0, resting: true))
        #expect(!over(sound: 2, picture: 2, resting: false, after: 60), "the limit needs three seconds")
        #expect(over(sound: 12, picture: .infinity, resting: false))
    }

    /// The decoder can run dry with film waiting for it: not the link's fault.
    @Test func aStopWithFilmWaitingIsNotCounted() {
        typealias Stall = NativeEnginePlayer.Stall
        #expect(!Stall.isForWantOfFilm(readAhead: 3.1, soundRanOut: false, decoderHasWork: false))
        #expect(!Stall.isForWantOfFilm(readAhead: 1.5, soundRanOut: false, decoderHasWork: true))
        #expect(Stall.isForWantOfFilm(readAhead: 2.5, soundRanOut: false, decoderHasWork: false), "the decoder keeps those itself")
        #expect(Stall.isForWantOfFilm(readAhead: 0, soundRanOut: true, decoderHasWork: true))
        var stall = Stall()
        stall.begin(film: 5, forWantOfFilm: false, at: 0)
        stall.begin(film: 6, forWantOfFilm: true, at: 0)
        #expect(!stall.isRepeated)
        stall.begin(film: 7, forWantOfFilm: false, at: 0)
        #expect(!stall.isRepeated)
        stall.begin(film: 8, forWantOfFilm: true, at: 0)
        #expect(stall.isRepeated)
    }

    /// Without sound the first stop goes on with the next pictures, as it always did.
    @Test func aSilentFilmWaitsOnlyWhenItsStopRepeats() {
        var stall = NativeEnginePlayer.Stall()
        func over(picture: Double) -> Bool {
            stall.isOver(sound: .infinity, picture: picture, readTo: 9, resting: false, rate: 1, at: 1)
        }
        stall.begin(film: 5, forWantOfFilm: true, at: 0)
        #expect(over(picture: 0.1))
        stall.begin(film: 8, forWantOfFilm: true, at: 0)
        #expect(!over(picture: 9.9) && over(picture: 10))
    }

    /// Film arrives only as far as the test lets it, whatever the machine's speed.
    private final class Tap: NativeMediaByteReader, @unchecked Sendable {
        private let local: NativeMediaFileReader
        private let condition = NSCondition()
        private let bytesPerSecond: Double
        private var end = Int64.max, cancelled = false
        init(_ file: String, bytesPerSecond: Double) throws {
            local = try NativeMediaFileReader(url: NativeEngineFixtures.url(file)); self.bytesPerSecond = bytesPerSecond
        }
        func open(to film: Double) { condition.withLock { end = Int64(film * bytesPerSecond); condition.broadcast() } }
        func cancel() { condition.withLock { cancelled = true; condition.broadcast() }; local.cancel() }
        func size() throws -> Int64 { try local.size() }
        func seek(to offset: Int64, relativeTo origin: Int32) throws -> Int64 { try local.seek(to: offset, relativeTo: origin) }
        func read(into buffer: UnsafeMutablePointer<UInt8>, count: Int) throws -> Int {
            let place = try local.seek(to: 0, relativeTo: SEEK_CUR), index = try local.size() * 98 / 100
            let room = condition.withLock {
                // The index, at the very end of the file, is always there.
                while !cancelled, place >= end, place < index { condition.wait() }
                return cancelled || place >= end ? Int64(count) : min(Int64(count), end - place)
            }
            return try local.read(into: buffer, count: Int(room))
        }
    }

    /// The clock a wait is measured with, moved only by the test. Each look at it is one look of the player.
    @MainActor private final class HeldClock {
        var time = ProcessInfo.processInfo.systemUptime
        private(set) var looks = 0
        func look() -> TimeInterval { looks += 1; return time }
    }

    /// A film on `tap`, playing at three times its speed so that its stops come soon.
    private func playing(_ tap: Tap, upTo film: Double, in player: NativeEnginePlayer) async throws {
        let input = try await Task.detached { try NativeMediaInput(reader: tap) }.value
        tap.open(to: film)
        player.showsSubtitles = false
        player.setRate(3)
        await player.open(input, limits: .init(videoSecondsAhead: 30))
        try #require(await NativeEngineFixtures.wait(8) { player.state == .playing }, "\(player.diagnostics)")
    }

    /// Stopped for want of film: with less than it takes to go on.
    private func stopped(_ player: NativeEnginePlayer) async -> Bool {
        await NativeEngineFixtures.wait(8) { player.state == .buffering && (player.videoReadAhead ?? 9) < NativeEnginePlayer.Stall.enough }
    }

    @Test func theSecondStopWaitsLongerAndAJumpStartsAfresh() async throws {
        let tap = try Tap("NativeSeekSixMinutesSilent.mkv", bytesPerSecond: 8_590)
        let player = NativeEnginePlayer(muted: true), clock = HeldClock()
        let view = try ContainerFixtures.mount(player.displayLayer)
        defer { player.close(); view.removeFromSuperview() }
        // Neither the limit nor the link's speed can end a wait here: only film can.
        player.machineClock = { clock.look() }
        try await playing(tap, upTo: 6, in: player)
        try #require(await stopped(player), "\(player.diagnostics)")
        tap.open(to: player.currentTime + 6)
        #expect(await NativeEngineFixtures.wait(4) { player.state == .playing }, "\(player.diagnostics)")
        try #require(await stopped(player), "\(player.diagnostics)")
        let held = player.currentTime
        tap.open(to: held + 6)
        try #require(await NativeEngineFixtures.wait(4) { player.bufferedTime > held + 4 })
        #expect(await !NativeEngineFixtures.wait(1) { player.state == .playing }, "\(player.diagnostics)")
        // The renderer refuses packed sound: the same film is read once more, and the wait is still the same wait.
        // A second more of film lets the reader out of the read it stands in: only then does it go back.
        player.fallbackToDecodedAudio()
        try #require(await NativeEngineFixtures.wait(4) { player.enqueuedAudioBuffers == 0 })
        tap.open(to: held + 7)
        try #require(await NativeEngineFixtures.wait(4) { player.enqueuedAudioBuffers > 0 && player.bufferedTime > held + 4 },
                     "\(player.diagnostics)")
        #expect(await !NativeEngineFixtures.wait(1) { player.state == .playing }, "\(player.diagnostics)")
        tap.open(to: held + 14)
        #expect(await NativeEngineFixtures.wait(4) { player.state == .playing }, "\(player.diagnostics)")

        tap.open(to: 206)
        player.seek(to: 200)
        try #require(await NativeEngineFixtures.wait(8) { player.state == .playing && player.currentTime > 200 }, "\(player.diagnostics)")
        try #require(await stopped(player), "\(player.diagnostics)")
        tap.open(to: player.currentTime + 6)
        #expect(await NativeEngineFixtures.wait(4) { player.state == .playing }, "\(player.diagnostics)")
    }

    /// Reports the video decoder as taken away until the renderer has been flushed.
    private final class LostDecoder: @unchecked Sendable {
        private let lock = NSLock()
        private var lost = false, flushes = 0
        func lose() { lock.withLock { lost = true } }
        func flushed() { lock.withLock { if lost { lost = false; flushes += 1 } } }
        var isLost: Bool { lock.withLock { lost } }
        var timesBack: Int { lock.withLock { flushes } }
    }

    /// The film is read again when the decoder comes back. Nobody asked to be elsewhere, so the link is still the slow one:
    /// a stop that is under way keeps its length, and one before the loss still counts.
    @Test(arguments: [true, false])
    func aLostDecoderDoesNotMakeASlowLinkForgotten(inTheStop: Bool) async throws {
        let tap = try Tap("NativeSeekSixMinutesSilent.mkv", bytesPerSecond: 8_590)
        let player = NativeEnginePlayer(muted: true), clock = HeldClock(), decoder = LostDecoder()
        let view = try ContainerFixtures.mount(player.displayLayer)
        defer { player.close(); view.removeFromSuperview() }
        player.machineClock = { clock.look() }
        player.mayDecode = { true }
        player.rendererTrouble = { _ in decoder.isLost ? .needsFlush("Operation Interrupted") : .none }
        player.flushVideo = { renderer, done in
            renderer.flush(removingDisplayedImage: false) { decoder.flushed(); done() }
        }
        try await playing(tap, upTo: 6, in: player)
        try #require(await stopped(player), "\(player.diagnostics)")
        var end = player.currentTime + 6
        tap.open(to: end)
        try #require(await NativeEngineFixtures.wait(4) { player.state == .playing }, "\(player.diagnostics)")
        if !inTheStop {
            let place = player.currentTime
            decoder.lose()
            try #require(await NativeEngineFixtures.wait(4) { decoder.timesBack == 1 }, "\(player.diagnostics)")
            // A second more of film lets the reader out of the read it stands in: only then does it go back.
            end += 1
            tap.open(to: end)
            try #require(await NativeEngineFixtures.wait(6) { player.state == .playing && player.currentTime > place + 0.5 },
                         "\(player.diagnostics)")
        }
        try #require(await stopped(player), "\(player.diagnostics)")
        let held = player.currentTime
        tap.open(to: held + 6)
        try #require(await NativeEngineFixtures.wait(4) { player.bufferedTime > held + 4 }, "\(player.diagnostics)")
        if inTheStop {
            decoder.lose()
            try #require(await NativeEngineFixtures.wait(4) { decoder.timesBack == 1 }, "\(player.diagnostics)")
            tap.open(to: held + 7)
            try #require(await NativeEngineFixtures.wait(4) { player.enqueuedAudioBuffers > 0 && player.bufferedTime > held + 4 },
                         "\(player.diagnostics)")
        }
        // Six seconds are ready: enough for a first stop, not for a second one.
        #expect(await !NativeEngineFixtures.wait(1) { player.state == .playing }, "\(player.diagnostics)")
        #expect(abs(player.currentTime - held) < 0.05)
        tap.open(to: held + 14)
        #expect(await NativeEngineFixtures.wait(4) { player.state == .playing }, "\(player.diagnostics)")
        #expect(decoder.timesBack == 1)
    }

    /// Without sound one picture was enough after a jump, and the film stopped again at once.
    @Test(arguments: [true, false])
    func aJumpWithoutSoundWaitsForASecondOfPictureUnlessPaused(plays: Bool) async throws {
        let tap = try Tap("NativeStallVideo.mkv", bytesPerSecond: 8_260)
        let player = NativeEnginePlayer(muted: true)
        let view = try ContainerFixtures.mount(player.displayLayer)
        defer { player.close(); view.removeFromSuperview() }
        try await playing(tap, upTo: 6, in: player)
        try #require(player.info?.selectedAudio == nil)
        if !plays { player.pause() }
        tap.open(to: 19.1)   // eight pictures, up to 18.67 s
        player.seek(to: 18)
        if plays {
            try #require(await NativeEngineFixtures.wait(5) { player.enqueuedVideoFrames > 0 && player.currentTime == 18 })
            #expect(await !NativeEngineFixtures.wait(0.7) { player.state == .playing }, "\(player.diagnostics)")
            tap.open(to: 21)
            #expect(await NativeEngineFixtures.wait(4) { player.state == .playing }, "\(player.diagnostics)")
        } else {
            #expect(await NativeEngineFixtures.wait(5) { player.state == .paused && player.firstVisibleTime != nil }, "\(player.diagnostics)")
        }
    }

    /// Pictures decoded here wait in a short queue. Once it is full, only the read edge shows that the link is alive;
    /// a server that stays connected and sends nothing must still be given up.
    @Test func aLongWaitLastsWhileFilmArrivesAndEndsWhenNoneDoes() async throws {
        let tap = try Tap("NativeStallVideo.mkv", bytesPerSecond: 8_260)
        let player = NativeEnginePlayer(muted: true)
        let view = try ContainerFixtures.mount(player.displayLayer)
        defer { player.close(); view.removeFromSuperview() }
        player.hardwareDecodingEnabled = false
        let clock = HeldClock()
        player.machineClock = { clock.look() }
        try await playing(tap, upTo: 4, in: player)
        try #require(player.info?.decodesVideo == true && player.info?.selectedAudio == nil)
        try #require(await stopped(player), "\(player.diagnostics)")
        let there = player.currentTime + 5
        tap.open(to: there)
        try #require(await NativeEngineFixtures.wait(4) { player.state == .playing }, "\(player.diagnostics)")
        try #require(await stopped(player), "\(player.diagnostics)")
        player.noProgressTimeout = 1.5
        let held = player.currentTime
        // Every step brings film that was not there, and half a second on the player's clock.
        for step in 1...13 {
            let before = player.bufferedTime
            tap.open(to: there + Double(step) * 0.5)
            try #require(await NativeEngineFixtures.wait(4) { player.bufferedTime > before }, "\(step) \(player.diagnostics)")
            let looks = clock.looks
            try #require(await NativeEngineFixtures.wait(4) { clock.looks > looks + 1 })
            clock.time += 0.5
        }
        #expect(player.state == .buffering && player.bufferedTime > held + 5, "\(player.diagnostics)")
        #expect(await NativeEngineFixtures.wait(4) { clock.time += 0.1; return player.state == .failed("The stream stopped responding.") },
                "\(player.diagnostics)")
    }

    /// A decoder that makes no more pictures than the test allows, whatever it is given.
    private final class LateDecoder: NativeAV1Hardware, @unchecked Sendable {
        private let condition = NSCondition()
        private var allowed: Int, made = 0
        private var current: CVPixelBuffer?
        init(allowed: Int) { self.allowed = allowed }
        func allow(_ pictures: Int) { condition.withLock { allowed = pictures; condition.broadcast() } }
        func decode(_ packet: UnsafeMutablePointer<AVPacket>, into frame: UnsafeMutablePointer<AVFrame>) throws -> Bool {
            condition.withLock { while made >= allowed { condition.wait() }; made += 1 }
            CVPixelBufferCreate(nil, 1_280, 720, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                                [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary] as CFDictionary, &current)
            guard let current else { return false }
            frame.pointee.format = AV_PIX_FMT_VIDEOTOOLBOX.rawValue
            frame.pointee.data.3 = Unmanaged.passUnretained(current).toOpaque().assumingMemoryBound(to: UInt8.self)
            frame.pointee.pts = packet.pointee.pts
            frame.pointee.best_effort_timestamp = packet.pointee.pts
            frame.pointee.duration = packet.pointee.duration
            return true
        }
        func flush() {}
        func reopen() {}
    }

    /// A decoder too slow for the film stops it again and again, with film waiting. Waiting for ten seconds of film would
    /// not make it faster: each stop ends with the next pictures, as before.
    @Test func aLateDecoderNeverWaitsForTheLink() async throws {
        let tap = try Tap("NativeMediaAV1SDR8Clock.mkv", bytesPerSecond: 89_710)
        let player = NativeEnginePlayer(muted: true), decoder = LateDecoder(allowed: 24)
        let view = try ContainerFixtures.mount(player.displayLayer)
        defer { decoder.allow(.max); player.close(); view.removeFromSuperview() }
        player.av1Hardware = { _ in decoder }
        try await playing(tap, upTo: 3.5, in: player)
        try #require(player.info?.hardwareDecode == true && player.info?.selectedAudio == nil)
        for pictures in [36, 48, 60] {
            try #require(await stopped(player), "\(pictures) \(player.diagnostics)")
            let held = player.currentTime
            decoder.allow(pictures)
            try #require(await NativeEngineFixtures.wait(4) { player.currentTime > held + 0.2 }, "\(pictures) \(player.diagnostics)")
        }
    }
}
