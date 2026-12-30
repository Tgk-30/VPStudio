import AVFoundation
import AVKit
import Combine
import SwiftUI
import Testing
import UIKit
import VideoToolbox
@testable import VPStudio

@MainActor
@Suite("Repeat, frame and held-speed controls")
struct PlayerTransportToolsTests {
    @Test func invalidMarkersCannotInvertOrShrinkAnActiveLoop() {
        let tools = VPPlayerEngine().transportTools
        tools.markB(at: 6, duration: 100)
        #expect(tools.mode == .off)
        tools.markA(at: 10, duration: 100)
        for value in [Double.nan, 9, 10, 10.5, 101] { tools.markB(at: value, duration: 100) }
        #expect(tools.mode == .start(10))
        tools.markB(at: 16, duration: 100)
        #expect(tools.mode == .section(10..<16))
        #expect(tools.bookmark(10.5) == 16)
        tools.markA(at: 20, duration: 100)
        #expect(tools.mode == .start(20))
        #expect(tools.bookmark(21) == 21)
    }

    @Test func sectionWaitsForARealLandingAndAnOutsideSeekExits() {
        let engine = VPPlayerEngine()
        let tools = engine.transportTools
        tools.markA(at: 4, duration: 90)
        tools.markB(at: 9, duration: 90)
        func tick(_ time: Double, busy: Bool = false, requested: Bool = true) -> Double? {
            tools.returnTarget(at: time, ended: false, requested: requested, busy: busy, titleStart: 0, titleEnd: 90)
        }
        tools.willSeek(to: 8)
        #expect(tick(9, requested: false) == nil)
        #expect(tick(9, busy: true) == nil)
        #expect(tick(9.02) == 4)
        tools.willSeek(to: 4)
        #expect(tick(4, busy: true) == nil)
        #expect(tick(9.1) == nil)
        #expect(tick(4.01) == nil)
        #expect(tick(9) == 4)
        tools.willSeek(to: 20)
        #expect(tools.mode == .off)
        #expect(tick(20) == nil)
    }

    @Test func steppingAcrossBReleasesTheLoopWithoutLosingTheNextPausedFrame() {
        let tools = VPPlayerEngine().transportTools
        let player = NSObject()
        let item = ObjectIdentifier(player)
        tools.markA(at: 4, duration: 60)
        tools.markB(at: 8, duration: 60)
        let token = tools.beginSystemFrameStep()
        tools.confirmSystemFrame(token, item: item, at: 7.92)
        tools.steppingFromAnchor()
        tools.pausedJump(for: item, to: 7.96)
        #expect(tools.mode == .section(4..<8) && tools.bookmark(7.96) == 8)
        tools.steppingFromAnchor()
        tools.pausedJump(for: item, to: 8)
        #expect(tools.mode == .off && tools.preparation(for: item, at: 8) == .ready)
        #expect(tools.bookmark(8.04) == 8.04)
        let target = tools.returnTarget(at: 8.04, ended: false, requested: true, busy: false,
                                        titleStart: 0, titleEnd: 60)
        #expect(target == nil)
    }

    @Test func aChapterBoundaryChangeCannotLoopOrBookmarkThePreviousEpisode() throws {
        let tools = VPPlayerEngine().transportTools
        tools.markA(at: 45, duration: 120)
        tools.markB(at: 65, duration: 120)
        try #require(tools.bookmark(59) == 65)
        let target = tools.returnTarget(at: 60, ended: true, requested: true, busy: false,
                                        titleStart: 30, titleEnd: 60)
        #expect(target == nil && tools.mode == .off)
        #expect(tools.bookmark(59) == 59)
        #expect(!tools.cancelsAutomaticNext(scheduled: true, resolution: nil, automatic: nil))
    }

    @Test func titleBeatsAnAutomaticNextAndDoesNotCrossEpisodeOrSource() {
        let engine = VPPlayerEngine()
        let tools = engine.transportTools
        tools.repeatTitle()
        let automatic = UUID()
        #expect(tools.cancelsAutomaticNext(scheduled: true, resolution: automatic, automatic: automatic))
        #expect(tools.cancelsAutomaticNext(scheduled: true, resolution: nil, automatic: nil))
        #expect(!tools.cancelsAutomaticNext(scheduled: true, resolution: UUID(), automatic: automatic))
        func end() -> Double? {
            tools.returnTarget(at: 60, ended: true, requested: true, busy: false, titleStart: 30, titleEnd: 60)
        }
        #expect(end() == 30)
        #expect(end() == nil)
        engine.resetSessionState()
        #expect(!tools.mode.repeats)
        #expect(end() == nil)
    }

    @Test func releaseDuringBufferingRestoresCurrentChoiceAndRejectsStaleGestures() {
        let engine = VPPlayerEngine()
        engine.playbackRate = 1.25
        engine.isPlaybackRequested = true
        let tools = engine.transportTools
        let source = tools.source
        let id = UUID()
        let start = tools.hold(id, source: source, requested: engine.isPlaybackRequested)
        #expect(start == 2 && engine.playbackRate == 1.25)
        engine.isBuffering = true
        engine.isPlaying = false
        let wrong = tools.release(UUID(), selectedRate: 1)
        #expect(wrong == nil)
        let end = tools.release(id, selectedRate: engine.playbackRate)
        #expect(end == 1.25 && tools.holdOwner == nil)
        engine.resetSessionState()
        let stale = tools.hold(id, source: source, requested: true)
        #expect(stale == nil)
    }

    @Test func embeddedPreparationIsOwnedByThePausedItemAndRejectsStaleCompletion() {
        let engine = VPPlayerEngine()
        let tools = engine.transportTools
        let first = NSObject(), next = NSObject()
        let item = ObjectIdentifier(first)
        func ready() {
            let token = tools.beginSystemFrameStep()
            #expect(tools.preparation(for: item, at: 2) == .preparing && tools.aligningSystemStep)
            tools.confirmSystemFrame(token, item: item, at: 2)
            #expect(tools.preparation(for: item, at: 2) == .ready && !tools.aligningSystemStep)
            #expect(tools.preparation(for: ObjectIdentifier(next), at: 2) == .notPrepared)
        }
        func unprepared() {
            #expect(tools.preparation(for: item, at: 2) == .notPrepared && !tools.aligningSystemStep)
        }
        unprepared()
        ready()
        engine.isPlaybackRequested = true
        unprepared()
        engine.isPlaybackRequested = false
        ready()
        engine.isPlaying = true
        unprepared()
        engine.isPlaying = false
        ready()
        tools.willSeek(to: 2) // even a seek to the same clock
        unprepared()
        ready()
        tools.endSystemFrameStep() // leaving the system engine
        unprepared()
        ready()
        tools.pausedJump(for: item, to: 3) // external seek, not a step
        unprepared()
        ready()
        engine.resetSessionState()
        unprepared()
        let pending = tools.beginSystemFrameStep()
        tools.willSeek(to: 4)
        tools.confirmSystemFrame(pending, item: item, at: 2)
        unprepared()
        let oldTitle = tools.beginSystemFrameStep()
        engine.resetSessionState()
        tools.confirmSystemFrame(oldTitle, item: item, at: 2)
        unprepared()
    }

    @Test func stepUsesPresentationOrderAndHonoursBothEdges() {
        var pts = PlayerPictureTimes()
        for t in [0.0, 0.118, 0.042, 0.080, 0.118, .nan] { pts.record(t) }
        func frame(_ direction: PlayerPictureTimes.Direction, _ time: Double, first: Double? = nil) -> Double? {
            pts.adjacent(direction, clock: time, firstVisible: first, rate: 24, end: 0.160)
        }
        #expect(frame(.backward, 0) == nil)
        #expect(frame(.forward, 0) == 0.042)
        #expect(frame(.backward, 0.075, first: 0.080) == 0.042)
        #expect(frame(.forward, 0.080) == 0.118)
        #expect(frame(.forward, 0.118) == nil)
        #expect(!PlayerFrameCommand.systemStep(.backward, at: 2, range: 0..<4, backward: false, forward: true).isEnabled)
        #expect(PlayerFrameCommand.systemStep(.forward, at: 2, range: 0..<4, backward: false, forward: true) == .step(1))
        #expect(!PlayerFrameCommand.systemStep(.forward, at: 4, range: 0..<4, backward: true, forward: true).isEnabled)
    }

    @Test func aSettlingPauseGivesNoFalseReasonAndASettledEndSaysSo() {
        func step(_ direction: PlayerPictureTimes.Direction, target: Double? = nil, awaiting: Bool = false,
                  settled: Bool) -> PlayerFrameCommand {
            .sessionStep(direction, target: target, canAwaitNextPicture: awaiting, isSettled: settled, range: 0..<4)
        }
        // Settling (the session isn't paused yet, or a seek or step is
        // landing): both buttons are off and neither claims there is no frame.
        for direction in [PlayerPictureTimes.Direction.forward, .backward] {
            let settling = step(direction, settled: false)
            #expect(settling == .unavailable("") && !settling.isEnabled)
        }
        // A settled pause with nothing either side says so.
        #expect(step(.forward, settled: true) == .unavailable("No next frame available."))
        #expect(step(.backward, settled: true) == .unavailable("No previous frame available."))
        #expect(step(.forward, target: 4.2, settled: true) == .unavailable("No next frame available."))
        // Available frames are unchanged by the settled state.
        #expect(step(.forward, target: 1.5, settled: true) == .next(before: 4))
        #expect(step(.forward, awaiting: true, settled: true) == .next(before: 4))
        #expect(step(.backward, target: 1.5, settled: true) == .seek(1.5))

        // Before the session step: the pause itself.
        func paused(available: Bool = true, requested: Bool, playing: Bool, ended: Bool = false) -> PlayerFrameCommand? {
            .notPaused(available: available, playbackRequested: requested, playing: playing, ended: ended)
        }
        let pause = PlayerFrameCommand.unavailable("Pause the video to move one frame.")
        // Playing, no pause asked for: the reason stays.
        #expect(paused(requested: true, playing: true) == pause)
        // A pause asked for and still settling: off, with no reason.
        let settlingPause = paused(requested: false, playing: true)
        #expect(settlingPause == .unavailable("") && settlingPause?.isEnabled == false)
        // Play asked for but not running yet, at the end, or unavailable: the reason stays.
        #expect(paused(requested: true, playing: false) == pause)
        #expect(paused(requested: false, playing: false, ended: true) == pause)
        #expect(paused(available: false, requested: false, playing: true) == pause)
        // Paused: stepping is decided by the session.
        #expect(paused(requested: false, playing: false) == nil)
    }

    @Test func controlsGrowAtLargestTextAndTheRailChangesWhenMarked() throws {
        let engine = VPPlayerEngine()
        engine.duration = 90
        engine.currentTime = 40
        let tools = engine.transportTools
        let timeline = PlayerEpisodeTimeline(sourceDuration: 90, sourceTime: 40, episodeInterval: 30..<60)
        func rail() throws -> Data {
            let view = PlayerRepeatRail(tools: tools, clock: timeline).frame(width: 250, height: 60)
                .background(.black)
            return try #require(ImageRenderer(content: view).uiImage?.pngData())
        }
        let before = try rail()
        tools.markA(at: 36, duration: 60)
        let a = try rail()
        tools.markB(at: 40, duration: 60)
        let ab = try rail()
        #expect(before != a && a != ab)
        var height: CGFloat = 0
        for size in [DynamicTypeSize.large, .accessibility5] {
            let controls = VStack {
                PlayerRepeatControls(engine: engine, episode: 30..<60, available: true, onRepeat: {})
                PlayerFrameControls(engine: engine, session: nil, player: nil, episode: nil, available: true, seek: { _ in })
                PlayerHoldSpeedControl(engine: engine, available: true, apply: { _ in })
            }.frame(width: 270).environment(\.dynamicTypeSize, size)
            let image = try #require(ImageRenderer(content: controls).uiImage)
            #expect(image.size.width == 270 && image.size.height >= 8 * 60)
            #expect(image.size.height > height)
            height = image.size.height
        }
    }
}

@MainActor
@Suite("Paused adjacent pictures on a silent session", .serialized)
struct NativeEngineFrameStepTests {
    @Test func systemStepsFollowTheItemsOwnCapabilitiesWhilePaused() async throws {
        let url = try NativeEngineFixtures.url("ForegroundResumeSilent.mp4")
        let player = AVPlayer(url: url)
        player.isMuted = true
        defer { player.replaceCurrentItem(with: nil) }
        let item = try #require(player.currentItem)
        // With no video consumer, the system reports step support but
        // advances a quarter-second. Use the same output as the live player.
        let monitor = try #require(AVPlayerEngine.makeDecodedFrameMonitor(for: player))
        defer { monitor.detach() }
        let ready = await NativeEngineFixtures.wait(12) { item.status == .readyToPlay }
        try #require(ready)
        let positioned = await player.seek(to: CMTime(value: 1, timescale: 1), toleranceBefore: .zero, toleranceAfter: .zero)
        try #require(positioned)
        let engine = VPPlayerEngine()
        engine.duration = item.duration.seconds
        engine.currentTime = item.currentTime().seconds
        let controls = PlayerFrameControls(engine: engine, session: nil, player: player,
            episode: nil, available: true) { _ in Issue.record("A system step must not be a guessed time seek") }
        let source = engine.transportTools.source
        for (direction, supported, delta) in [(PlayerPictureTimes.Direction.forward, item.canStepForward, 1.0 / 24),
                                              (.backward, item.canStepBackward, -1.0 / 24)] {
            let start = item.currentTime().seconds
            let sent = controls.perform(direction, source: source)
            #expect(sent == supported)
            if sent {
                let moved = await NativeEngineFixtures.wait(6) { abs(item.currentTime().seconds - start - delta) < 0.005 }
                #expect(moved, "expected step \(delta), observed \(item.currentTime().seconds - start)")
            }
            #expect(player.rate == 0)
        }
        engine.resetSessionState()
        let stale = controls.perform(.forward, source: source)
        #expect(!stale)
    }

    @Test func pausedLookaheadUsesPresentationOrderWithoutConsumingTheQueue() throws {
        let queue = NativeEngineSampleQueue()
        for index in [7, 4, 6, 5] {
            var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 24),
                presentationTimeStamp: CMTime(value: Int64(index), timescale: 24), decodeTimeStamp: .invalid)
            var sample: CMSampleBuffer?
            let status = CMSampleBufferCreate(allocator: nil, dataBuffer: nil, dataReady: true,
                makeDataReadyCallback: nil, refcon: nil, formatDescription: nil, sampleCount: 1,
                sampleTimingEntryCount: 1, sampleTimingArray: &timing, sampleSizeEntryCount: 0,
                sampleSizeArray: nil, sampleBufferOut: &sample)
            try #require(status == noErr)
            let picture = try #require(sample)
            if index == 4 { NativeEngineSamples.hide(picture) }
            queue.append(picture, generation: queue.generation)
        }
        #expect(queue.nextPicture(after: 3.0 / 24) == 5.0 / 24)
        #expect(queue.nextPicture(after: 5.0 / 24) == 6.0 / 24)
        #expect(queue.nextPicture(after: 7.0 / 24) == nil)
        #expect(queue.level.count == 4)
        let popped = queue.pop()
        let first = try #require(popped)
        #expect(CMSampleBufferGetPresentationTimeStamp(first).seconds == 7.0 / 24)
        queue.reset()
        #expect(queue.nextPicture(after: 0) == nil)
    }

    // Use the actual 24 fps pictures, not buffer identities: a flush may put
    // the very same frame on a new surface. This file has no audio track.
    @Test func firstForwardAfterLivePauseShowsTheNextPictureAndBackRestoresIt() async throws {
        let url = try NativeEngineFixtures.url("ForegroundResumeSilent.mp4")
        let session = VPPlaybackSession(muted: true)
        let window = try await VPSessionFixture.displayWindow()
        session.view.frame = CGRect(x: 0, y: 0, width: 320, height: 180)
        window.addSubview(session.view)
        defer { session.shutdown(); session.view.removeFromSuperview() }
        session.prepare(.init(stream: .nativeLocal(url), start: 0, autoplay: true))
        let engine = VPPlayerEngine()
        func pixels() throws -> Data {
            let picture = try #require(session.thumbnail())
            return try #require(UIImage(cgImage: picture).pngData())
        }
        var landed: Bool?
        var targets: [Double] = []
        let controls = PlayerFrameControls(engine: engine, session: session, player: nil, episode: nil, available: true) { t in
            targets.append(t)
            session.seek(to: t) { landed = $0 }
        }
        let source = engine.transportTools.source
        for (round, delay) in [0.56, 0.36, 0.29].enumerated() {
            let resume = session.currentTime
            if session.state == .paused { session.play() }
            let running = await NativeEngineFixtures.wait(12) {
                session.state == .playing && session.currentTime > resume + delay && session.hasDisplayedPicture
            }
            try #require(running)
            session.pause()
            let paused = await NativeEngineFixtures.wait(6) { session.state == .paused && session.hasDisplayedPicture }
            try #require(paused)
            try await Task.sleep(for: .milliseconds(90))
            engine.duration = session.duration
            engine.currentTime = session.currentTime
            let before = try pixels()
            let start = session.currentTime
            let preview = session.adjacentFrame(.forward)
            try #require(preview != nil || session.canAwaitNextPicture)
            try await Task.sleep(for: .milliseconds(75))
            let still = try pixels()
            #expect(session.currentTime == start && before == still)
            targets.removeAll()
            for direction in [PlayerPictureTimes.Direction.forward, .backward] {
                landed = nil
                let sent = controls.perform(direction, source: source)
                // Which branch refused, if any (one run in 20 under heavy load).
                try #require(sent, """
                    round \(round) \(direction): state \(session.state), \
                    adjacentFrame \(String(describing: session.adjacentFrame(direction))), \
                    canAwaitNextPicture \(session.canAwaitNextPicture), \
                    hasDisplayedPicture \(session.hasDisplayedPicture), isHoldingStill \(session.isHoldingStill)
                    """)
                let settled = await NativeEngineFixtures.wait(12) { landed != nil && session.state == .paused }
                try #require(settled && landed == true)
                engine.currentTime = session.currentTime
                let shown = try pixels()
                #expect(!session.isPlaying)
                #expect((shown == before) == (direction == .backward), "pause \(start), targets \(targets)")
            }
            try #require(targets.count == 2)
            #expect(abs(targets[0] - targets[1] - 1.0 / 24) < 0.001)
        }
        // A Play command overtaking a queued step must not seek later.
        let pending = controls.perform(.forward, source: source)
        try #require(pending)
        session.play()
        let resumed = await NativeEngineFixtures.wait(6) {
            session.isPlaying && session.currentTime > targets[1] + 0.1
        }
        #expect(resumed && targets.count == 2)
    }

    /// Which fixture picture a displayed buffer shows, from its own decoded
    /// frames (decode only; the file has no audio track). Surface identity
    /// says nothing: a fresh decode of one frame arrives on a new surface.
    private struct DecodedFixtureFrames {
        private var signatures: [[UInt8]] = []

        init(_ url: URL, count: Int) async throws {
            let asset = AVURLAsset(url: url)
            let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
            let reader = try AVAssetReader(asset: asset)
            let output = AVAssetReaderTrackOutput(track: track,
                outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
            reader.add(output)
            try #require(reader.startReading())
            while signatures.count < count, let sample = output.copyNextSampleBuffer() {
                if let picture = CMSampleBufferGetImageBuffer(sample), let signature = Self.signature(picture) {
                    signatures.append(signature)
                }
            }
            reader.cancelReading()
            try #require(signatures.count == count)
        }

        static func signature(_ picture: CVPixelBuffer) -> [UInt8]? {
            var image: CGImage?
            guard VTCreateCGImageFromCVPixelBuffer(picture, options: nil, imageOut: &image) == noErr, let image else { return nil }
            var pixels = [UInt8](repeating: 0, count: 64 * 36)
            let drawn = pixels.withUnsafeMutableBytes { raw -> Bool in
                guard let context = CGContext(data: raw.baseAddress, width: 64, height: 36, bitsPerComponent: 8,
                    bytesPerRow: 64, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
                else { return false }
                context.draw(image, in: CGRect(x: 0, y: 0, width: 64, height: 36))
                return true
            }
            return drawn ? pixels : nil
        }

        /// The decoded frame number, only when one frame matches clearly.
        func index(of picture: CVPixelBuffer?) -> Int? {
            guard let picture, let signature = Self.signature(picture) else { return nil }
            let distances = signatures.map { zip($0, signature).reduce(0) { $0 + abs(Int($1.0) - Int($1.1)) } }
            guard let best = distances.indices.min(by: { distances[$0] < distances[$1] }) else { return nil }
            let runnerUp = distances.indices.filter { $0 != best }.map { distances[$0] }.min() ?? .max
            return distances[best] * 8 < runnerUp ? best : nil
        }
    }

    // A stopped clock moved to the next picture's time does not reliably
    // present that picture (in the simulator it almost never did within
    // 140 ms). So "no new surface yet" is no evidence that the viewer was
    // already on it. At quarter speed a picture stays about 170 ms, so a
    // pause 70 ms after one appears leaves the screen on the picture the
    // clock is in, with the next one not yet handed to the display.
    @Test func nextFrameFromAPauseInsideAPictureShowsTheFollowingOne() async throws {
        let url = try NativeEngineFixtures.url("ForegroundResumeSilent.mp4")
        let frames = try await DecodedFixtureFrames(url, count: 72)
        let session = VPPlaybackSession(muted: true)
        let window = try await VPSessionFixture.displayWindow()
        session.view.frame = CGRect(x: 0, y: 0, width: 320, height: 180)
        window.addSubview(session.view)
        defer { session.shutdown(); session.view.removeFromSuperview() }
        session.prepare(.init(stream: .nativeLocal(url), start: 0, autoplay: true))
        let running = await NativeEngineFixtures.wait(12) { session.state == .playing && session.hasDisplayedPicture }
        try #require(running)
        session.rate = 0.25
        try await Task.sleep(for: .milliseconds(250))
        let current = session.displayedPicture()
        let advanced = await NativeEngineFixtures.wait(3) {
            DisplayedPictureProbe.changed(from: current, to: session.displayedPicture())
        }
        try #require(advanced)
        try await Task.sleep(for: .milliseconds(70))
        session.pause()
        let paused = await NativeEngineFixtures.wait(6) { session.state == .paused }
        try #require(paused)
        // Anything the display had already been handed has appeared by now.
        try await Task.sleep(for: .milliseconds(200))
        let before = try #require(frames.index(of: session.displayedPicture()))
        let clockPicture = Int((session.currentTime * 24 + 0.000_001).rounded(.down))
        try #require(before == clockPicture, "screen \(before), clock \(session.currentTime)")

        let engine = VPPlayerEngine()
        engine.duration = session.duration
        engine.currentTime = session.currentTime
        var landed: Bool?
        var targets: [Double] = []
        let controls = PlayerFrameControls(engine: engine, session: session, player: nil, episode: nil, available: true) { t in
            targets.append(t)
            session.seek(to: t) { landed = $0 }
        }
        for (direction, expected) in [(PlayerPictureTimes.Direction.forward, before + 1), (.backward, before)] {
            landed = nil
            let sent = controls.perform(direction, source: engine.transportTools.source)
            try #require(sent)
            let settled = await NativeEngineFixtures.wait(12) { landed != nil && session.state == .paused }
            try #require(settled && landed == true)
            engine.currentTime = session.currentTime
            #expect(frames.index(of: session.displayedPicture()) == expected, "\(direction) from \(before), targets \(targets)")
            #expect(!session.isPlaying)
        }
        #expect(targets.count == 2)
    }

    /// A silent session paused inside a picture at quarter speed (see the
    /// test above), so Next has to show candidates before its final picture.
    private func sessionPausedInsideAPicture(_ frames: DecodedFixtureFrames, url: URL,
                                             window: UIWindow) async throws -> (VPPlaybackSession, Int) {
        let session = VPPlaybackSession(muted: true)
        session.view.frame = CGRect(x: 0, y: 0, width: 320, height: 180)
        window.addSubview(session.view)
        session.prepare(.init(stream: .nativeLocal(url), start: 0, autoplay: true))
        let running = await NativeEngineFixtures.wait(12) { session.state == .playing && session.hasDisplayedPicture }
        try #require(running)
        session.rate = 0.25
        try await Task.sleep(for: .milliseconds(250))
        let current = session.displayedPicture()
        let advanced = await NativeEngineFixtures.wait(3) {
            DisplayedPictureProbe.changed(from: current, to: session.displayedPicture())
        }
        try #require(advanced)
        try await Task.sleep(for: .milliseconds(70))
        session.pause()
        let paused = await NativeEngineFixtures.wait(6) { session.state == .paused }
        try #require(paused)
        try await Task.sleep(for: .milliseconds(200))
        let before = try #require(frames.index(of: session.displayedPicture()))
        let clockPicture = Int((session.currentTime * 24 + 0.000_001).rounded(.down))
        try #require(before == clockPicture, "screen \(before), clock \(session.currentTime)")
        return (session, before)
    }

    private func controls(for session: VPPlaybackSession, landed: @escaping (Bool) -> Void) -> (PlayerFrameControls, VPPlayerEngine) {
        let engine = VPPlayerEngine()
        engine.duration = session.duration
        engine.currentTime = session.currentTime
        let controls = PlayerFrameControls(engine: engine, session: session, player: nil, episode: nil, available: true) { t in
            session.seek(to: t, completion: landed)
        }
        return (controls, engine)
    }

    // The viewer sees only the picture they were on, then the final one: the
    // candidates the step presents stay under a still of the original, which
    // leaves on the same turn as the host seek's completion.
    @Test func aStepShowsTheOriginalPictureUntilItsFinalPictureIsOnScreen() async throws {
        let url = try NativeEngineFixtures.url("ForegroundResumeSilent.mp4")
        let frames = try await DecodedFixtureFrames(url, count: 72)
        let window = try await VPSessionFixture.displayWindow()
        let (session, before) = try await sessionPausedInsideAPicture(frames, url: url, window: window)
        defer { session.shutdown(); session.view.removeFromSuperview() }
        var landed: Bool?
        var heldAtCompletion: Bool?
        let (controls, engine) = controls(for: session) { result in
            heldAtCompletion = session.isHoldingStill || session.view.isShowingStill
            landed = result
        }
        let sent = controls.perform(.forward, source: engine.transportTools.source)
        try #require(sent)
        var underneath = Set<Int>()
        let deadline = ContinuousClock.now + .seconds(12)
        while landed == nil, ContinuousClock.now < deadline {
            #expect(session.isHoldingStill && session.view.isShowingStill)
            #expect(frames.index(of: session.displayedPicture()) == before, "the room and thumbnails read the held picture")
            if let shown = frames.index(of: session.displayedPictureRenderer.displayedPixelBuffer()) { underneath.insert(shown) }
            try await Task.sleep(for: .milliseconds(2))
        }
        try #require(landed == true)
        #expect(heldAtCompletion == false, "the still left on the completion turn")
        #expect(!session.isHoldingStill && !session.view.isShowingStill)
        #expect(frames.index(of: session.displayedPicture()) == before + 1)
        #expect(underneath.contains { $0 != before }, "the step presented candidates under the still: \(underneath)")
    }

    /// What a room mirror handed to its publisher, and whether the session
    /// held a still at that moment (written on the mirror thread).
    private final class MirroredPictures: @unchecked Sendable {
        private let lock = NSLock()
        private var entries: [(picture: CVPixelBuffer, held: Bool)] = []
        func record(_ picture: CVPixelBuffer, held: Bool) { lock.withLock { entries.append((picture, held)) } }
        var all: [(picture: CVPixelBuffer, held: Bool)] { lock.withLock { entries } }
        func reset() { lock.withLock { entries.removeAll() } }
    }

    // The room screen shows what the window shows: while a step holds the
    // original picture, the mirror publishes nothing else, then the final one.
    @Test func theRoomMirrorPublishesOnlyTheHeldPictureUntilTheStepLands() async throws {
        let url = try NativeEngineFixtures.url("ForegroundResumeSilent.mp4")
        let frames = try await DecodedFixtureFrames(url, count: 72)
        let window = try await VPSessionFixture.displayWindow()
        let (session, before) = try await sessionPausedInsideAPicture(frames, url: url, window: window)
        let publisher = RoomFramePublisher()
        publisher.begin(renderer: AVSampleBufferVideoRenderer(), packing: nil)
        let mirrored = MirroredPictures()
        let held = session.heldStill
        publisher.observePublishedSources { mirrored.record($0, held: held.picture != nil) }
        let mirror = RoomNativeMirror(source: session.displayedPictureRenderer, publisher: publisher, held: held)
        defer { mirror.stop(); publisher.end(); session.shutdown(); session.view.removeFromSuperview() }
        let started = await NativeEngineFixtures.wait(3) { !mirrored.all.isEmpty }
        try #require(started)
        var landed: Bool?
        let (controls, engine) = controls(for: session) { landed = $0 }
        let sent = controls.perform(.forward, source: engine.transportTools.source)
        try #require(sent)
        let settled = await NativeEngineFixtures.wait(12) { landed != nil }
        try #require(settled && landed == true)
        let final = await NativeEngineFixtures.wait(3) {
            mirrored.all.contains { !$0.held && frames.index(of: $0.picture) == before + 1 }
        }
        #expect(final, "the room never received the final picture")
        let duringStep = mirrored.all.filter(\.held).map { frames.index(of: $0.picture) }
        #expect(duringStep.allSatisfy { $0 == before }, "the room showed \(duringStep) while the still held \(before)")
    }

    @Test func playOrCloseDuringAStepRemovesTheStillAtOnce() async throws {
        let url = try NativeEngineFixtures.url("ForegroundResumeSilent.mp4")
        let frames = try await DecodedFixtureFrames(url, count: 72)
        let window = try await VPSessionFixture.displayWindow()
        for closes in [false, true] {
            let (session, _) = try await sessionPausedInsideAPicture(frames, url: url, window: window)
            defer { session.shutdown(); session.view.removeFromSuperview() }
            var landed: Bool?
            let (controls, engine) = controls(for: session) { landed = $0 }
            let sent = controls.perform(.forward, source: engine.transportTools.source)
            try #require(sent)
            try #require(session.isHoldingStill && session.view.isShowingStill)
            if closes { session.close() } else { session.play() }
            #expect(!session.isHoldingStill && !session.view.isShowingStill, closes ? "Close" : "Play")
            if !closes {
                let playing = await NativeEngineFixtures.wait(6) { session.isPlaying }
                #expect(playing && landed == nil)
            }
        }
    }

    // Whatever ends a step, including a host that never seeks, a still is
    // never left standing over a moving picture.
    @Test func aStillNeverStandsOverAPlayingPicture() async throws {
        let url = try NativeEngineFixtures.url("ForegroundResumeSilent.mp4")
        let frames = try await DecodedFixtureFrames(url, count: 72)
        let window = try await VPSessionFixture.displayWindow()
        let (session, _) = try await sessionPausedInsideAPicture(frames, url: url, window: window)
        defer { session.shutdown(); session.view.removeFromSuperview() }
        var overPlaying = 0
        func sample() { if session.isPlaying, session.isHoldingStill || session.view.isShowingStill { overPlaying += 1 } }
        // A host that declines the seek: the step resolves with nothing to replace the still.
        let declined = session.stepForward(before: session.duration) { _ in }
        try #require(declined)
        let released = await NativeEngineFixtures.wait(12) { sample(); return !session.isHoldingStill }
        #expect(released && !session.view.isShowingStill)
        // A completed step, then playback, then a step overtaken by Play.
        var landed: Bool?
        let (controls, engine) = controls(for: session) { landed = $0 }
        engine.currentTime = session.currentTime
        let first = controls.perform(.forward, source: engine.transportTools.source)
        try #require(first)
        let settled = await NativeEngineFixtures.wait(12) { sample(); return landed != nil }
        try #require(settled)
        session.play()
        _ = await NativeEngineFixtures.wait(1) { sample(); return false }
        session.pause()
        let paused = await NativeEngineFixtures.wait(6) { sample(); return session.state == .paused }
        try #require(paused)
        engine.currentTime = session.currentTime
        let overtaken = controls.perform(.forward, source: engine.transportTools.source)
        try #require(overtaken)
        session.play()
        _ = await NativeEngineFixtures.wait(1) { sample(); return false }
        #expect(session.isPlaying && overPlaying == 0)
    }

    @Test func systemFirstStepFromMidFrameUsesDisplayedTimeAndReturnsToTheSamePixels() async throws {
        let url = try NativeEngineFixtures.url("ForegroundResumeSilent.mp4")
        let player = AVPlayer(url: url)
        player.isMuted = true
        defer { player.replaceCurrentItem(with: nil) }
        let item = try #require(player.currentItem)
        let monitor = try #require(AVPlayerEngine.makeDecodedFrameMonitor(for: player))
        defer { monitor.detach() }
        let output = try #require(item.outputs.compactMap { $0 as? AVPlayerItemVideoOutput }.first)
        func picture() -> (time: Double, pixels: Data)? {
            var time = CMTime.invalid
            guard let frame = output.copyPixelBuffer(forItemTime: item.currentTime(), itemTimeForDisplay: &time),
                  time.isNumeric, let cg = frame.cgImage(), let data = UIImage(cgImage: cg).pngData() else { return nil }
            return (time.seconds, data)
        }
        player.play()
        let playing = await NativeEngineFixtures.wait(12) {
            player.timeControlStatus == .playing && item.currentTime().seconds > 0.55
        }
        try #require(playing)
        player.pause()
        let stopped = await NativeEngineFixtures.wait(6) { player.timeControlStatus == .paused && picture() != nil }
        try #require(stopped)
        let before = try #require(picture())
        let engine = VPPlayerEngine()
        engine.duration = item.duration.seconds
        engine.currentTime = item.currentTime().seconds
        let controls = PlayerFrameControls(engine: engine, session: nil, player: player,
            episode: nil, available: true) { _ in Issue.record("Do not substitute a guessed time seek") }
        for (direction, supported) in [(PlayerPictureTimes.Direction.forward, item.canStepForward),
                                       (.backward, item.canStepBackward)] {
            let sent = controls.perform(direction, source: engine.transportTools.source)
            #expect(sent == supported)
            guard sent else { break }
            let expected = before.time + (direction == .forward ? 1.0 / 24 : 0)
            let moved = await NativeEngineFixtures.wait(6) {
                guard let shown = picture() else { return false }
                return abs(shown.time - expected) < 0.001 && (shown.pixels == before.pixels) == (direction == .backward)
            }
            #expect(moved, "expected \(expected), item at \(item.currentTime().seconds)")
            #expect(player.rate == 0)
        }
    }

    @Test func preparedEmbeddedStepPublishesTheFinalPausedPictureThroughTimeJumped() async throws {
        let url = try NativeEngineFixtures.url("ForegroundResumeSilent.mp4")
        let player = AVPlayer(url: url)
        player.isMuted = true
        let item = try #require(player.currentItem)
        let window = try await VPSessionFixture.displayWindow()
        let parent = try #require(window.rootViewController)
        let presentation = NativeApplePlayerPresentation()
        let empty = AnyView(EmptyView())
        let controller = presentation.embeddedController(player: player, information: .init(title: "Silent"),
            overlay: empty, interactiveOverlay: false, subtitles: empty, tools: empty)
        parent.addChild(controller)
        controller.view.frame = CGRect(x: 0, y: 0, width: 400, height: 225)
        parent.view.addSubview(controller.view)
        controller.didMove(toParent: parent)
        defer {
            controller.willMove(toParent: nil)
            controller.view.removeFromSuperview()
            controller.removeFromParent()
            presentation.reset()
            player.replaceCurrentItem(with: nil)
        }
        let monitor = try #require(AVPlayerEngine.makeDecodedFrameMonitor(for: player))
        defer { monitor.detach() }
        let engine = VPPlayerEngine()
        let subscriber = NotificationCenter.default.publisher(for: AVPlayerItem.timeJumpedNotification)
            .receive(on: RunLoop.main).sink { notification in
                guard let changed = notification.object as? AVPlayerItem, changed === player.currentItem else { return }
                engine.publishPausedFrameTime(changed, player: player)
            }
        defer { subscriber.cancel() }
        player.play()
        let playing = await NativeEngineFixtures.wait(12) {
            player.timeControlStatus == .playing && item.currentTime().seconds > 0.4 && monitor.pollForNewDecodedFrame()
        }
        try #require(playing)
        // Stop late in a real frame, not at a seek boundary. The fixture is
        // 24 fps starting at zero. No arithmetic frame rate in the control.
        let deadline = ContinuousClock.now + .seconds(3)
        while ContinuousClock.now < deadline {
            let frame = item.currentTime().seconds * 24
            if (0.70...0.93).contains(frame - floor(frame)) { break }
            try await Task.sleep(for: .milliseconds(2))
        }
        player.pause()
        let paused = await NativeEngineFixtures.wait(6) { player.timeControlStatus == .paused }
        try #require(paused && controller.view.window === window)
        let start = item.currentTime().seconds
        engine.duration = item.duration.seconds
        engine.currentTime = start
        let controls = PlayerFrameControls(engine: engine, session: nil, player: player, episode: nil,
            available: true, usesNativePlayerSurface: true) { _ in Issue.record("An embedded step is not a seek") }
        let output = try #require(item.outputs.compactMap { $0 as? AVPlayerItemVideoOutput }.first)
        func picture() -> (time: Double, pixels: Data)? {
            var pts = CMTime.invalid
            guard let frame = output.copyPixelBuffer(forItemTime: item.currentTime(), itemTimeForDisplay: &pts),
                  pts.isNumeric, let cg = frame.cgImage(), let data = UIImage(cgImage: cg).pngData() else { return nil }
            return (pts.seconds, data)
        }
        let available = await NativeEngineFixtures.wait(6) { picture() != nil }
        try #require(available && item.canStepForward && item.canStepBackward)
        let anchor = try #require(picture())
        let source = engine.transportTools.source
        #expect(controls.systemFramePreparation == .notPrepared)
        #expect(!controls.perform(.forward, source: source))
        #expect(!controls.perform(.backward, source: source))
        #expect(item.currentTime().seconds == start)
        let started = controls.prepareSystemFrame(source: source)
        try #require(started && controls.systemFramePreparation == .preparing)
        #expect(!controls.prepareSystemFrame(source: source))
        #expect(!controls.perform(.forward, source: source))
        let settled = await NativeEngineFixtures.wait(6) {
            controls.systemFramePreparation == .ready && abs(engine.currentTime - anchor.time) < 0.001
                && abs(item.currentTime().seconds - anchor.time) < 0.001 && picture()?.pixels == anchor.pixels
        }
        try #require(settled)
        for direction in [PlayerPictureTimes.Direction.forward, .backward] {
            let sent = controls.perform(direction, source: source)
            try #require(sent && !engine.transportTools.aligningSystemStep)
            let expected = anchor.time + (direction == .forward ? 1.0 / 24 : 0)
            let received = await NativeEngineFixtures.wait(6) {
                guard let shown = picture() else { return false }
                return abs(engine.currentTime - expected) < 0.001 && abs(item.currentTime().seconds - expected) < 0.001
                    && abs(shown.time - expected) < 0.001 && (shown.pixels == anchor.pixels) == (direction == .backward)
            }
            #expect(received, "anchor \(anchor.time), wanted \(expected), item \(item.currentTime().seconds), publication \(engine.currentTime)")
            #expect(player.rate == 0 && player.timeControlStatus == .paused)
            #expect(controls.systemFramePreparation == .ready)
        }
        monitor.detach()
        #expect(controls.systemFramePreparation == .notPrepared)
        #expect(!controls.perform(.forward, source: source))
        #expect(!controls.prepareSystemFrame(source: source))
        #expect(controls.systemFramePreparationError != nil)
        #expect(!controls.perform(.forward, source: source))
    }

    @Test func forwardAndBackAreSinglePausedPictureSeeks() async throws {
        let session = VPPlaybackSession(muted: true)
        let window = try VPSessionFixture.requireDisplayWindow()
        session.view.frame = CGRect(x: 0, y: 0, width: 320, height: 180)
        window.addSubview(session.view)
        defer { session.close(); session.view.removeFromSuperview() }
        // Video only, four pictures per second. Each picture encodes its index in luma.
        let url = try NativeEngineFixtures.url("NativeSeekDiscontinuous.ts")
        session.prepare(.init(stream: .nativeLocal(url), start: 0, autoplay: false))
        let ready = await NativeEngineFixtures.wait(12) {
            session.state == .paused && session.hasDisplayedPicture && session.adjacentFrame(.forward) != nil
        }
        try #require(ready)
        #expect(session.adjacentFrame(.backward) == nil)
        for (direction, index) in [(PlayerPictureTimes.Direction.forward, 1.0), (.backward, 0.0)] {
            let target = try #require(session.adjacentFrame(direction))
            #expect(abs(target - index / 4) < 0.005)
            var result: Bool?
            session.seek(to: target) { result = $0 }
            #expect(session.adjacentFrame(direction) == nil)
            let settled = await NativeEngineFixtures.wait(12) { result != nil && session.state == .paused }
            try #require(settled && result == true)
            let actual = try #require(session.displayedPicture().flatMap(ContainerFixtures.frameNumber))
            #expect(abs(actual - index) < 0.5)
        }
    }
}
