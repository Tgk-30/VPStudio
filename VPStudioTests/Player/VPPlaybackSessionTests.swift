import AVFoundation
import Foundation
import Testing
import UIKit
@testable import VPStudio

@MainActor
@Suite("VPStudio playback session", .serialized)
struct VPPlaybackSessionTests {
    private func request(_ name: String, start: TimeInterval = 0, autoplay: Bool = true,
                         rules: VPPlaybackSession.AuthoredRules = .init()) throws -> VPPlaybackSession.Request {
        VPPlaybackSession.Request(stream: StreamInfo.nativeLocal(try NativeEngineFixtures.url(name)), start: start,
                                  autoplay: autoplay, rules: rules)
    }

    private final class Log {
        var states: [VPPlaybackSession.State] = []
        var times: [TimeInterval] = []
        var finished = false
        var error: Error?
    }

    private func observe(_ session: VPPlaybackSession) -> Log {
        let log = Log()
        session.onStateChanged = { log.states.append($0) }
        session.onTimeChanged = { time, _ in log.times.append(time) }
        session.onFinish = { log.finished = true; log.error = $0 }
        return log
    }

    @Test func itPlaysReportsTimeAndClosesCleanly() async throws {
        let session = VPPlaybackSession(muted: true)
        let log = observe(session)
        session.prepare(try request("NativeMediaTwoEpisodes.mkv"))
        #expect(await NativeEngineFixtures.wait(10) { session.state == .playing })
        #expect(await NativeEngineFixtures.wait(5) { (log.times.last ?? 0) > 0.5 })
        #expect(session.duration > 9 && session.chapters.count == 2 && session.audioTracks.count == 1)
        #expect(log.states.first == .preparing)
        session.close()
        #expect(session.state == .idle && session.duration == 0)
    }

    @Test func anEpisodeStopsAtItsBoundaryAndPlaysOnAfterSeekingOut() async throws {
        var rules = VPPlaybackSession.AuthoredRules()
        rules.section = { chapters, _ in chapters.count == 2 ? chapters[0].start..<chapters[1].start : nil }
        let session = VPPlaybackSession(muted: true)
        let log = observe(session)
        defer { session.close() }
        session.prepare(try request("NativeMediaTwoEpisodes.mkv", start: 3.5, rules: rules))
        #expect(await NativeEngineFixtures.wait(10) { log.finished })
        #expect(log.error == nil && session.state == .ended)
        #expect(session.completedSectionEnd == 5 && session.currentTime == 5)
        session.seek(to: 7)
        session.play()
        #expect(session.activeAuthoredSection == nil && session.completedSectionEnd == nil)
        #expect(await NativeEngineFixtures.wait(10) { session.state == .playing && session.currentTime > 7 })
    }

    /// F32: the system's Play and its Play/Pause button after the end. Nothing starts, and the system is told so. After a
    /// jump back both work.
    @Test func systemPlayAfterTheEndSaysThatNothingIsLeft() async throws {
        let session = VPPlaybackSession(muted: true)
        let controls = VPPlaybackSystemControls(session: session)
        defer { controls.invalidate(); session.close() }
        session.prepare(try request("NativeMediaTwoEpisodes.mkv", start: 8))
        try #require(await NativeEngineFixtures.wait(10) { session.state == .ended }, "\(session.state)")
        let end = session.currentTime
        #expect(controls.perform(.play) == .noActionableNowPlayingItem)
        #expect(controls.perform(.toggle) == .noActionableNowPlayingItem)
        #expect(await !NativeEngineFixtures.wait(0.5) { session.state != .ended }, "\(session.state)")
        #expect(session.currentTime == end)
        session.seek(to: 1)
        try #require(await NativeEngineFixtures.wait(10) { session.state == .playing }, "\(session.state)")
        #expect(controls.perform(.toggle) == .success)
        try #require(await NativeEngineFixtures.wait(5) { session.state == .paused }, "\(session.state)")
        #expect(controls.perform(.play) == .success)
        #expect(await NativeEngineFixtures.wait(5) { session.state == .playing }, "\(session.state)")
    }

    /// With a page behind the session, the same press asks the page to start the film over, once, and the system hears the
    /// page's answer. Pause does not ask, nor does anything before the end.
    @Test func systemPlayAfterTheEndAsksThePageForReplay() async throws {
        let session = VPPlaybackSession(muted: true)
        let controls = VPPlaybackSystemControls(session: session)
        defer { controls.invalidate(); session.close() }
        var asked = 0, answer = true
        session.onReplayAsked = { asked += 1; return answer }
        session.prepare(try request("NativeMediaTwoEpisodes.mkv", start: 7))
        try #require(await NativeEngineFixtures.wait(10) { session.state == .playing }, "\(session.state)")
        #expect(controls.perform(.pause) == .success && controls.perform(.play) == .success)
        #expect(asked == 0, "the film was not over")
        try #require(await NativeEngineFixtures.wait(10) { session.state == .ended }, "\(session.state)")
        #expect(controls.perform(.play) == .success)
        #expect(asked == 1)
        #expect(controls.perform(.toggle) == .success)
        #expect(asked == 2)
        answer = false
        #expect(controls.perform(.play) == .noActionableNowPlayingItem)
        #expect(controls.perform(.toggle) == .noActionableNowPlayingItem)
        #expect(asked == 4)
        _ = controls.perform(.pause)
        #expect(asked == 4 && session.state == .ended)
        session.shutdown()
        #expect(session.onReplayAsked == nil)
    }

    /// What the system says when a call takes the sound away, and when it gives it back.
    private func interruption(_ type: AVAudioSession.InterruptionType, resume: Bool = false) {
        NotificationCenter.default.post(name: AVAudioSession.interruptionNotification, object: nil, userInfo: [
            AVAudioSessionInterruptionTypeKey: type.rawValue,
            AVAudioSessionInterruptionOptionKey: (resume ? AVAudioSession.InterruptionOptions.shouldResume : []).rawValue])
    }

    enum Call: CaseIterable { case duringTheFilm, twice, withoutLeaveToGoOn, whilePaused, pausedMeanwhile, pausedAgainMeanwhile }

    /// A call pauses the film and its end lets it go on, but only a film that was meant to play: a pause the viewer made, before
    /// the call or during it, stays.
    @Test(arguments: Call.allCases)
    func onlyAFilmThatPlayedGoesOnAfterACall(_ call: Call) async throws {
        let session = VPPlaybackSession(muted: true)
        let controls = VPPlaybackSystemControls(session: session)
        defer { controls.invalidate(); session.close() }
        func reaches(_ state: VPPlaybackSession.State) async -> Bool { await NativeEngineFixtures.wait(10) { session.state == state } }
        session.prepare(try request("NativeMediaTwoEpisodes.mkv", start: 1))
        try #require(await reaches(.playing), "\(session.state)")
        if call == .whilePaused {
            #expect(controls.perform(.pause) == .success)
            try #require(await reaches(.paused), "\(session.state)")
        }
        interruption(.began)
        try #require(await reaches(.paused), "\(session.state)")
        if call == .twice { interruption(.began) }
        // The call has paused it already; the viewer's own Pause says it is to stay so.
        if call == .pausedMeanwhile { #expect(controls.perform(.pause) == .success) }
        if call == .pausedAgainMeanwhile {
            #expect(controls.perform(.play) == .success)
            try #require(await reaches(.playing), "\(session.state)")
            #expect(controls.perform(.pause) == .success)
            try #require(await reaches(.paused), "\(session.state)")
        }
        interruption(.ended, resume: call != .withoutLeaveToGoOn)
        if call == .duringTheFilm || call == .twice {
            #expect(await reaches(.playing), "\(session.state)")
        } else {
            #expect(await !NativeEngineFixtures.wait(1) { session.state != .paused }, "\(session.state)")
        }
        // The next call begins afresh.
        #expect(controls.perform(.play) == .success)
        try #require(await reaches(.playing), "\(session.state)")
        interruption(.began)
        try #require(await reaches(.paused), "\(session.state)")
        interruption(.ended, resume: true)
        #expect(await reaches(.playing), "\(session.state)")
    }

    /// The end of a phone call is not a press: it lets the film go on that the call had paused, and leaves an ended one alone.
    @Test func theEndOfAnInterruptionNeverStartsAnEndedFilmOver() async throws {
        let session = VPPlaybackSession(muted: true)
        let controls = VPPlaybackSystemControls(session: session)
        defer { controls.invalidate(); session.close() }
        var asked = 0
        session.onReplayAsked = { asked += 1; return true }
        session.prepare(try request("NativeMediaTwoEpisodes.mkv", start: 8))
        try #require(await NativeEngineFixtures.wait(10) { session.state == .ended }, "\(session.state)")
        interruption(.began)
        interruption(.ended, resume: true)
        #expect(await !NativeEngineFixtures.wait(1) { session.state != .ended }, "\(session.state)")
        #expect(asked == 0)
        session.seek(to: 1)
        try #require(await NativeEngineFixtures.wait(10) { session.state == .playing }, "\(session.state)")
        interruption(.began)
        try #require(await NativeEngineFixtures.wait(5) { session.state == .paused }, "\(session.state)")
        interruption(.ended, resume: true)
        #expect(await NativeEngineFixtures.wait(5) { session.state == .playing }, "a paused film goes on: \(session.state)")
    }

    @Test func aSavedPositionFromAnotherEpisodeIsRefused() async throws {
        var rules = VPPlaybackSession.AuthoredRules()
        rules.validate = { requested, chapters, duration in
            .outsideEpisode(requested: requested, duration: duration, episodeStart: chapters.first?.start ?? 0)
        }
        let session = VPPlaybackSession(muted: true)
        let log = observe(session)
        defer { session.close() }
        session.prepare(try request("NativeMediaTwoEpisodes.mkv", start: 7, rules: rules))
        #expect(await NativeEngineFixtures.wait(10) { log.finished })
        let refusal = try #require(log.error as? VPPlaybackSession.StartRefusal)
        #expect(refusal == .outsideEpisode(requested: 7, duration: session.duration > 0 ? session.duration : refusal.duration,
                                           episodeStart: 0))
        if case .failed = session.state {} else { Issue.record("Expected failed, got \(session.state)") }
    }

    @Test func embeddedSubtitlesComeThroughTheSessionModel() async throws {
        let session = VPPlaybackSession(muted: true)
        defer { session.close() }
        session.prepare(try request("NativeMediaLateCaption.mkv", start: 9, autoplay: false))
        #expect(await NativeEngineFixtures.wait(10) { session.subtitles.tracks.count == 1 })
        session.subtitles.select(session.subtitles.tracks.first)
        #expect(await NativeEngineFixtures.wait(5) {
            session.subtitles.parts.first?.text?.string.contains("began before the keyframe") == true
        })
    }

    @Test func aRewrappedPictureIsNotANewFrameOrACompletedSeek() async throws {
        let session = VPPlaybackSession(muted: true)
        let window = try await VPSessionFixture.displayWindow()
        session.view.frame = CGRect(x: 0, y: 0, width: 320, height: 180)
        window.addSubview(session.view)
        defer { session.close(); session.view.removeFromSuperview() }
        session.prepare(try request("NativeSeekDiscontinuous.ts", autoplay: false))
        try #require(await NativeEngineFixtures.wait(8) { session.state == .paused && session.hasDisplayedPicture },
            "\(VPSessionFixture.status(session, in: window))")
        let generation = session.renderedVideoFrameGeneration
        #expect(session.renderedVideoFrameGeneration == generation)
        var completed: Bool?
        var observed: Double?
        session.seek(to: 12.6) { success in
            completed = success
            observed = session.displayedPicture().flatMap(ContainerFixtures.frameNumber)
        }
        try #require(await NativeEngineFixtures.wait(5) { completed != nil })
        #expect(completed == true && observed == 51)
        let changed = session.renderedVideoFrameGeneration
        #expect(changed > generation)
        #expect(session.renderedVideoFrameGeneration == changed)
    }

    @Test func aPausedSeekCompletesOnTheTargetPicture() async throws {
        let session = VPPlaybackSession(muted: true)
        // Displayed-picture queries only answer for a layer that's on screen.
        let window = try await VPSessionFixture.displayWindow()
        session.view.frame = CGRect(x: 0, y: 0, width: 320, height: 180)
        window.addSubview(session.view)
        defer { session.close(); session.view.removeFromSuperview() }
        session.prepare(try request("NativeMediaTwoEpisodes.mkv", autoplay: false))
        #expect(await NativeEngineFixtures.wait(10) { session.state == .paused && session.hasDisplayedPicture },
            "\(VPSessionFixture.status(session, in: window))")
        var completed: Bool?
        session.seek(to: 6) { completed = $0 }
        #expect(await NativeEngineFixtures.wait(5) { completed != nil })
        #expect(completed == true)
        #expect(abs(session.currentTime - 6) < 0.2, "\(session.currentTime)")
        #expect(session.state == .paused)
    }
}

private extension VPPlaybackSession.StartRefusal {
    var duration: TimeInterval {
        switch self {
        case .atOrBeyondEnd(_, let duration), .outsideEpisode(_, let duration, _): duration
        }
    }
}
