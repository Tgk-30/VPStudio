import AVFoundation
import Foundation
import Testing
import UIKit
@testable import VPStudio

/// Every seek and every audio-delay change restarts the engine (feeds stopped,
/// both renderers flushed, the file read again, the main thread waiting on
/// each step). A held arrow key, a run of Skip presses or of Earlier / Later
/// taps used to do that per press. The session now sends the first at once and
/// keeps only the newest while the one before is settling.
///
/// SILENT, checkable by reading (this suite is in engine-suites.txt on that basis):
/// - Every session here is made with `VPPlaybackSession(muted: true, …)`, which
///   sets `isMuted` on the audio renderer before anything is opened
///   (`NativeEnginePlayer.init(muted:)`); no test unmutes or changes volume.
/// - `NativeMediaTwoEpisodes.mkv` has one AAC track of digital silence
///   (ffmpeg volumedetect: mean and max -91.0 dB, measured 2026-12-22).
/// - `ForegroundResumeSilent.mp4` has no audio track (ffprobe: one h264 stream).
/// - Nothing here touches a network: the one custom source reads the first
///   fixture from memory.
@MainActor
@Suite("VPStudio playback session seek bursts", .serialized)
struct VPPlaybackSessionSeekBurstTests {
    private final class Log {
        var sent: [TimeInterval] = []
        var delays: [TimeInterval] = []
        var states: [VPPlaybackSession.State] = []
    }

    private func request(autoplay: Bool, _ name: String = "NativeMediaTwoEpisodes.mkv") throws -> VPPlaybackSession.Request {
        VPPlaybackSession.Request(stream: StreamInfo.nativeLocal(try NativeEngineFixtures.url(name)), autoplay: autoplay)
    }

    private func logged(_ session: VPPlaybackSession) -> Log {
        let log = Log()
        session.onSeekSent = { log.sent.append($0) }
        session.onAudioDelaySent = { log.delays.append($0) }
        session.onStateChanged = { log.states.append($0) }
        return log
    }

    /// A session playing the ten-second fixture, off screen: there a seek
    /// settles when the clock resumes at its target.
    private func playing() async throws -> (VPPlaybackSession, Log) {
        let session = VPPlaybackSession(muted: true)
        let log = logged(session)
        session.prepare(try request(autoplay: true))
        let started = await NativeEngineFixtures.wait(10) { session.state == .playing && session.currentTime > 0.2 }
        if !started { session.close() }
        try #require(started, "the fixture never started playing")
        return (session, log)
    }

    /// The silent fixture read from memory, with a switch that makes every
    /// later read wait: the engine then makes no progress and fails by its
    /// own no-progress limit.
    private final class StallableReader: NativeMediaByteReader, @unchecked Sendable {
        private let bytes: Data
        private let gate = NSCondition()
        private var index = 0
        private var stalled = false
        private var cancelled = false
        init(_ bytes: Data) { self.bytes = bytes }
        func stall() { gate.lock(); stalled = true; gate.unlock() }
        func read(into buffer: UnsafeMutablePointer<UInt8>, count: Int) throws -> Int {
            gate.lock()
            defer { gate.unlock() }
            while stalled, !cancelled { gate.wait(until: Date().addingTimeInterval(0.1)) }
            if cancelled { throw CancellationError() }
            let length = min(count, bytes.count - index)
            guard length > 0 else { return 0 }
            bytes.copyBytes(to: UnsafeMutableBufferPointer(start: buffer, count: length), from: index..<(index + length))
            index += length
            return length
        }
        func seek(to offset: Int64, relativeTo origin: Int32) throws -> Int64 {
            gate.lock()
            defer { gate.unlock() }
            let base = origin == SEEK_CUR ? index : origin == SEEK_END ? bytes.count : 0
            let position = Int64(base).addingReportingOverflow(offset)
            guard !position.overflow, (0...Int64(bytes.count)).contains(position.partialValue) else {
                throw NativeMediaHTTPRangeReader.Failure.invalidSeek
            }
            index = Int(position.partialValue)
            return position.partialValue
        }
        func size() throws -> Int64 { Int64(bytes.count) }
        func cancel() { gate.lock(); cancelled = true; gate.broadcast(); gate.unlock() }
    }

    // MARK: The rule

    @Test func onlyAnOrdinarySeekWaitsBehindAnOrdinarySeekAndOnlyForAWhile() {
        func holds(pending: Bool = true, pendingStep: Bool = false, newStep: Bool = false, age: TimeInterval = 0.1) -> Bool {
            VPPlaybackSession.holdsSeek(pending: pending, pendingIsFrameStep: pendingStep, newIsFrameStep: newStep,
                                        pendingAge: age, limit: 0.5)
        }
        #expect(holds())
        #expect(!holds(pending: false), "the first press goes straight through")
        #expect(!holds(newStep: true), "a frame step's own seek is exact and never waits")
        #expect(!holds(pendingStep: true), "nothing waits behind a frame step's seek")
        #expect(holds(age: 0.49))
        #expect(!holds(age: 0.5), "a seek that cannot settle is interrupted, as every seek used to be")
        #expect(VPPlaybackSession.heldSeekLimit == 0.5)
    }

    // MARK: Seeks

    @Test func aSingleSeekGoesStraightToTheEngine() async throws {
        let (session, log) = try await playing()
        defer { session.close() }
        var finished: Bool?
        session.seek(to: 6) { finished = $0 }
        #expect(log.sent == [6], "sent before the call returned")
        #expect(session.state == .seeking)
        let settled = await NativeEngineFixtures.wait(8) { finished != nil }
        #expect(settled && finished == true)
        #expect(log.sent == [6])
        #expect(session.currentTime >= 6 && session.currentTime < 8.5, "\(session.currentTime)")
    }

    @Test func aBurstSendsTheFirstTargetAtOnceAndThenOnlyTheLast() async throws {
        let (session, log) = try await playing()
        defer { session.close() }
        var results: [TimeInterval: Bool] = [:]
        var statesWhenTheLastLanded: [VPPlaybackSession.State]?
        log.states.removeAll()
        for target in [2.0, 3, 4, 7] {
            session.seek(to: target) {
                results[target] = $0
                if target == 7 { statesWhenTheLastLanded = log.states }
            }
        }
        #expect(log.sent == [2], "the first press is not delayed; the later ones wait")
        #expect(session.currentTime == 7, "the clock is where the viewer asked to be")
        #expect(results[3] == false && results[4] == false, "a replaced target reports like an interrupted seek")
        #expect(results[7] == nil)

        let landed = await NativeEngineFixtures.wait(8) { results[7] != nil }
        #expect(landed && results[7] == true)
        #expect(log.sent == [2, 7], "two restarts for four presses")
        #expect(results[2] != nil, "the first seek was answered too")
        let between = try #require(statesWhenTheLastLanded)
        let seekingThroughout = between.allSatisfy { $0 == .seeking }
        #expect(seekingThroughout, "no playing or paused state was reported between the two: \(between)")
        let resumed = await NativeEngineFixtures.wait(3) { session.state == .playing }
        #expect(resumed)
        #expect(session.currentTime >= 7 && session.currentTime < 9.5, "\(session.currentTime)")
    }

    @Test func aChapterJumpInABurstKeepsItsExactTarget() async throws {
        let (session, log) = try await playing()
        defer { session.close() }
        let chapter = try #require(session.chapters.last?.start)
        try #require(chapter > 0)
        var landed: Bool?
        session.seek(to: 1.25)
        session.seek(to: 8.75)
        session.seek(to: chapter) { landed = $0 }
        #expect(session.currentTime == chapter)
        let done = await NativeEngineFixtures.wait(8) { landed != nil }
        #expect(done && landed == true)
        #expect(log.sent == [1.25, chapter], "the chapter's own start, not a neighbour of it")
        #expect(session.currentTime >= chapter && session.currentTime < chapter + 2.5, "\(session.currentTime)")

        // And as the only press, it is sent as it is.
        log.sent.removeAll()
        session.seek(to: chapter)
        #expect(log.sent == [chapter])
    }

    @Test func closingMidBurstSendsNothingMoreAndReportsBothSeeksAsNotFinished() async throws {
        let (session, log) = try await playing()
        var results: [TimeInterval: Bool] = [:]
        session.seek(to: 2) { results[2] = $0 }
        session.seek(to: 7) { results[7] = $0 }
        session.close()
        #expect(results[2] == false && results[7] == false)
        #expect(session.state == .idle && session.currentTime == 0)
        _ = await NativeEngineFixtures.wait(0.4) { false }
        #expect(log.sent == [2], "nothing is sent to a closed file")
    }

    @Test func aTrackChangeMidBurstStillLandsOnTheLastTarget() async throws {
        let (session, log) = try await playing()
        defer { session.close() }
        let track = try #require(session.selectedAudio)
        var landed: Bool?
        session.seek(to: 2)
        session.seek(to: 7) { landed = $0 }
        // Choosing a track restarts the engine where it is, which is still the first target.
        session.selectAudio(track)
        #expect(session.currentTime == 7)
        let done = await NativeEngineFixtures.wait(8) { landed != nil }
        #expect(done && landed == true)
        #expect(log.sent == [2, 7])
        #expect(session.selectedAudio == track)
        #expect(session.currentTime >= 7 && session.currentTime < 9.5, "\(session.currentTime)")
    }

    @Test func aRebuildMidBurstReopensAtTheLastTarget() async throws {
        let (session, log) = try await playing()
        defer { session.close() }
        var results: [TimeInterval: Bool] = [:]
        session.seek(to: 2) { results[2] = $0 }
        session.seek(to: 7) { results[7] = $0 }
        session.rebuild()
        #expect(results[2] == false && results[7] == false, "the reopen interrupts both")
        #expect(session.initialPosition == 7, "and starts where the viewer last asked to be")
        let reopened = await NativeEngineFixtures.wait(12) { session.state == .playing && session.currentTime >= 7 }
        #expect(reopened, "\(session.state) at \(session.currentTime)")
        #expect(log.sent == [2], "the reopen starts at the target itself")
    }

    @Test func aTargetIsNotHeldBehindASeekThatCannotSettle() async throws {
        // Paused and off screen a seek's picture is never seen, so it cannot settle before its 1.5 s grace.
        let session = VPPlaybackSession(muted: true)
        let log = logged(session)
        defer { session.close() }
        session.heldSeekLimit = 0.1
        session.prepare(try request(autoplay: false))
        let paused = await NativeEngineFixtures.wait(10) { session.state == .paused }
        try #require(paused)
        var sentWhenFirstWasAnswered: Int?
        var firstResult: Bool?
        session.seek(to: 2) { firstResult = $0; sentWhenFirstWasAnswered = log.sent.count }
        session.seek(to: 7)
        #expect(log.sent == [2])
        let answered = await NativeEngineFixtures.wait(3) { sentWhenFirstWasAnswered != nil }
        #expect(answered)
        // Settling by itself answers the first seek and only then sends the next;
        // being interrupted answers it after the newer target has gone to the engine.
        #expect(sentWhenFirstWasAnswered == 2 && firstResult == false)
        #expect(log.sent == [2, 7])
    }

    @Test func aFrameStepsSeekIsSentAtOnceAndNothingWaitsBehindIt() async throws {
        let window = try await VPSessionFixture.displayWindow()
        let session = VPPlaybackSession(muted: true)
        let log = logged(session)
        session.view.frame = CGRect(x: 0, y: 0, width: 320, height: 180)
        window.addSubview(session.view)
        defer { session.shutdown(); session.view.removeFromSuperview() }
        session.prepare(try request(autoplay: true, "ForegroundResumeSilent.mp4"))
        let running = await NativeEngineFixtures.wait(12) { session.state == .playing && session.hasDisplayedPicture }
        try #require(running, "\(VPSessionFixture.status(session, in: window))")
        session.rate = 0.25
        try await Task.sleep(for: .milliseconds(400))
        session.pause()
        let ready = await NativeEngineFixtures.wait(6) { session.state == .paused && session.isReadyToStepFrames }
        try #require(ready)
        try await Task.sleep(for: .milliseconds(200))

        var stepTarget: TimeInterval?
        var sentAfterTheStepsSeek: [TimeInterval] = []
        var sentAfterTheOrdinarySeek: [TimeInterval] = []
        let later = session.currentTime + 3
        let started = session.stepForward(before: session.duration) { target in
            stepTarget = target
            session.seek(to: target)
            sentAfterTheStepsSeek = log.sent
            // An ordinary seek while the step's own seek is pending is not held behind it.
            session.seek(to: later)
            sentAfterTheOrdinarySeek = log.sent
        }
        try #require(started)
        #expect(!session.stepForward(before: session.duration) { _ in }, "one step at a time, as before")
        let resolved = await NativeEngineFixtures.wait(12) { stepTarget != nil }
        try #require(resolved, "the step never resolved a target")
        let target = try #require(stepTarget)
        #expect(sentAfterTheStepsSeek == [target], "the step's exact target, at once")
        #expect(sentAfterTheOrdinarySeek == [target, later])
        #expect(!session.isHoldingStill, "the ordinary seek took the still down, as it always has")
    }

    /// What a Skip press does: ten seconds on from where the clock says the
    /// viewer is. The clock is the waiting target while one waits, so presses
    /// add up instead of each starting from the place the engine has reached.
    @Test func threeSkipsOfTenSecondsInOneBurstLandThirtySecondsOn() async throws {
        let session = VPPlaybackSession(muted: true)
        let log = logged(session)
        defer { session.close() }
        // Thirty-six seconds of picture, no audio track.
        session.prepare(try request(autoplay: true, "ForegroundResumeSilent.mp4"))
        let started = await NativeEngineFixtures.wait(10) { session.state == .playing && session.currentTime > 0.2 }
        try #require(started)
        let start = session.currentTime
        try #require(start < 5, "\(start)")
        var landed: Bool?
        session.seek(to: session.currentTime + 10)
        #expect(session.currentTime == start + 10)
        session.seek(to: session.currentTime + 10)
        #expect(abs(session.currentTime - (start + 20)) < 0.000_001)
        session.seek(to: session.currentTime + 10) { landed = $0 }
        #expect(abs(session.currentTime - (start + 30)) < 0.000_001, "three presses, thirty seconds")
        #expect(log.sent == [start + 10], "only the first press has reached the engine")

        let done = await NativeEngineFixtures.wait(10) { landed != nil }
        #expect(done && landed == true)
        #expect(log.sent.count == 2)
        #expect(abs((log.sent.last ?? 0) - (start + 30)) < 0.000_001, "the engine is sent the sum, not the last ten seconds")
        #expect(session.currentTime >= start + 30 - 0.01 && session.currentTime < start + 33, "\(session.currentTime)")
    }

    // MARK: The end of playback with something waiting

    @Test func anEngineFailureDropsTheWaitingSeekKeepsTheWaitingDelayAndSendsNothingMore() async throws {
        let reader = StallableReader(try Data(contentsOf: NativeEngineFixtures.url("NativeMediaTwoEpisodes.mkv")))
        // One second without progress is a failure here (the app's limit is 25 s).
        let session = VPPlaybackSession(muted: true, noProgressTimeout: 1) { _, _ in
            Task.detached { try NativeMediaInput(reader: reader, container: .matroska) }
        }
        let log = logged(session)
        var failure: Error?
        var finishes = 0
        session.onFinish = { failure = $0; finishes += 1 }
        defer { session.close() }
        // Not the fixture's own address: a failure is recorded against the stream it is given.
        let unique = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("seek-burst-\(UUID().uuidString).mkv")
        session.prepare(.init(stream: StreamInfo.nativeLocal(unique), autoplay: true))
        let started = await NativeEngineFixtures.wait(10) { session.state == .playing && session.currentTime > 0.2 }
        try #require(started, "\(session.state)")
        session.heldSeekLimit = 60 // the second target waits for as long as the first is unsettled

        reader.stall() // from here every read waits: the engine can make no progress
        var results: [TimeInterval: Bool] = [:]
        session.seek(to: 6) { results[6] = $0 }
        session.seek(to: 8) { results[8] = $0 }
        #expect(session.setAudioDelay(0.1))
        #expect(session.setAudioDelay(0.2))
        #expect(log.sent == [6] && log.delays == [0.1])
        #expect(session.currentTime == 8 && session.audioDelay == 0.2)

        let failed = await NativeEngineFixtures.wait(8) { finishes > 0 }
        try #require(failed, "the engine never gave up: \(session.diagnostics)")
        #expect(failure != nil && session.decoderState == .error)
        #expect(results[6] == false && results[8] == false, "both seeks are answered, neither as finished")
        #expect(session.audioDelay == 0.2, "the delay asked for last is still the viewer's choice")
        _ = await NativeEngineFixtures.wait(0.5) { false }
        #expect(log.sent == [6] && log.delays == [0.1], "nothing is sent to a failed engine")
        #expect(finishes == 1)
        // Closing stores it, as it does for a delay that was waiting when the player closed.
        session.close()
        #expect(session.audioDelay == 0.2)
        #expect(log.sent == [6] && log.delays == [0.1], "stored with nothing open, not sent as a restart")
    }

    /// Plays into a second layer that is on no screen, so no picture is ever seen, and it is not the
    /// window's own layer, whose resumed clock would do instead. A seek then has nothing to settle on
    /// for 1.5 s (`seekPictureGrace`), while the file ends one engine tick (50 ms) after the clock
    /// resumes at its end: the end always comes first. Otherwise the resumed clock is nearly always
    /// seen first, and these tests never reached the end's own path. Keep the layer while it plays.
    private func makeTheEndComeFirst(_ session: VPPlaybackSession) async throws -> AVSampleBufferDisplayLayer {
        let unseen = AVSampleBufferDisplayLayer()
        session.useRenderer(unseen.sampleBufferRenderer)
        let resumed = await NativeEngineFixtures.wait(10) { session.state == .playing }
        try #require(resumed && !session.hasDisplayedPicture, "\(session.diagnostics)")
        return unseen
    }

    /// The viewer goes to the end and at once asks to be back at 2: the film goes on
    /// there and is not reported as finished, whether or not it ended in between.
    @Test(arguments: [true, false])
    func aPressBackFromTheEndIsNotLost(theEndComesFirst: Bool) async throws {
        let (session, log) = try await playing()
        defer { session.close() }
        let unseen = theEndComesFirst ? try await makeTheEndComeFirst(session) : nil
        defer { withExtendedLifetime(unseen) {} }
        session.heldSeekLimit = 60
        var results: [TimeInterval: Bool] = [:]
        var finishes = 0
        session.onFinish = { _ in finishes += 1 }
        log.states = []
        let end = session.duration
        session.seek(to: end) { results[end] = $0 }
        session.seek(to: 2) { results[2] = $0 }
        #expect(log.sent == [end])
        let sent = await NativeEngineFixtures.wait(10) { log.sent.count == 2 || finishes > 0 }
        try #require(sent && log.sent == [end, 2], "the press back was lost: \(log.sent), finishes \(finishes)")
        // The seek to the end was cut short by the next one, not completed.
        if theEndComesFirst { #expect(results[end] == false) }
        let running = await NativeEngineFixtures.wait(10) { results[2] != nil && session.state == .playing && session.currentTime > 2.2 }
        #expect(running && session.currentTime < end, "\(session.state) at \(session.currentTime)")
        #expect(finishes == 0 && !log.states.contains(.ended), "the film is not over")
    }

    /// The same at the end of an episode inside a combined file: the first seek
    /// lands just before the episode's end, the next one leaves the episode.
    @Test(arguments: [true, false])
    func aSkipPastTheEpisodesEndIsNotTakenForTheEpisodeFinishing(theEndComesFirst: Bool) async throws {
        let session = VPPlaybackSession(muted: true)
        let log = logged(session)
        defer { session.close() }
        var rules = VPPlaybackSession.AuthoredRules()
        rules.section = { _, _ in 0..<5 }
        var opening = try request(autoplay: true)
        opening.rules = rules
        session.prepare(opening)
        let started = await NativeEngineFixtures.wait(10) { session.state == .playing && session.currentTime > 0.2 }
        try #require(started)
        let unseen = theEndComesFirst ? try await makeTheEndComeFirst(session) : nil
        defer { withExtendedLifetime(unseen) {} }
        session.heldSeekLimit = 60
        var finishes = 0
        var landed: Bool?
        session.onFinish = { _ in finishes += 1 }
        log.states = []
        session.seek(to: 4.96)
        #expect(session.activeAuthoredSection == 0..<5)
        session.seek(to: 7) { landed = $0 }
        #expect(session.activeAuthoredSection == nil, "the viewer has asked to leave the episode")
        let sent = await NativeEngineFixtures.wait(10) { log.sent.count == 2 || finishes > 0 }
        try #require(sent && log.sent == [4.96, 7], "the skip was lost: \(log.sent), finishes \(finishes)")
        let running = await NativeEngineFixtures.wait(10) { landed != nil && session.state == .playing && session.currentTime > 7 }
        #expect(running, "\(session.state) at \(session.currentTime)")
        #expect(finishes == 0 && !log.states.contains(.ended) && session.completedSectionEnd == nil)
        #expect(session.activeAuthoredSection == nil)
    }

    // MARK: Audio delay

    @Test func theFirstDelayChangeIsAppliedAtOnceAndABurstAddsOnlyTheLast() async throws {
        let (session, log) = try await playing()
        defer { session.close() }
        try #require(session.supportsAudioTiming)
        #expect(session.setAudioDelay(0.1))
        #expect(log.delays == [0.1], "one tap moves the sound at once")
        #expect(session.setAudioDelay(0.2))
        #expect(session.setAudioDelay(0.3))
        #expect(session.setAudioDelay(0.4))
        #expect(log.delays == [0.1], "the later taps wait for the first refill")
        #expect(session.audioDelay == 0.4, "the readout is the value asked for last")
        let applied = await NativeEngineFixtures.wait(8) { log.delays.count == 2 }
        #expect(applied)
        #expect(log.delays == [0.1, 0.4], "two refills for four taps")
        let playingAgain = await NativeEngineFixtures.wait(8) { session.state == .playing }
        #expect(playingAgain)
        #expect(session.audioDelay == 0.4)
        // A tap on its own afterwards is again applied at once.
        #expect(session.setAudioDelay(0))
        #expect(log.delays == [0.1, 0.4, 0])
    }

    @Test func aWaitingDelayObeysTheSameBoundsAndSurvivesClose() async throws {
        let (session, log) = try await playing()
        #expect(!session.setAudioDelay(2.5) && !session.setAudioDelay(.nan), "refused when applied at once")
        #expect(session.setAudioDelay(0.1))
        #expect(!session.setAudioDelay(2.5) && !session.setAudioDelay(-2.5) && !session.setAudioDelay(.infinity),
                "and refused the same way while a refill is in flight")
        #expect(session.audioDelay == 0.1, "a refused value replaces nothing")
        #expect(session.setAudioDelay(2) && session.setAudioDelay(-2), "the bounds themselves are accepted")
        #expect(session.setAudioDelay(0.35))
        session.close()
        #expect(session.audioDelay == 0.35, "the value asked for last is the one kept for the next open")
        #expect(log.delays.first == 0.1)
    }
}
