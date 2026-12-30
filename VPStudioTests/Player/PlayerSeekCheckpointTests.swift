import AVFoundation
import AVKit
import Foundation
import Metal
import QuartzCore
import SwiftUI
import Synchronization
import Testing
@testable import VPStudio

@Suite("Watch checkpoint during a seek")
struct PlayerSeekCheckpointTests {
    @Test func pendingAndWrongLandingsKeepTheConfirmedPosition() throws {
        let owner = identity()
        var hold = PlayerSeekCheckpoint()
        let started = hold.begin(owner: owner, from: 26.5, to: 61)
        let request = try #require(started)
        #expect(hold.heldPosition(for: owner) == 26.5)
        hold.confirmResumedPicture(owner: owner)
        #expect(hold.heldPosition(for: owner) == 26.5)
        hold.resolve(request, owner: owner, acknowledgedPosition: 57, tolerance: 0.05)
        #expect(hold.heldPosition(for: owner) == 26.5)
        hold.confirmResumedPicture(owner: identity())
        #expect(hold.heldPosition(for: owner) == 26.5)
        hold.confirmResumedPicture(owner: owner)
        #expect(hold.heldPosition(for: owner) == nil)
    }

    /// A run of skips is several seeks here and at most two at the engine
    /// (`VPPlaybackSession` keeps only the newest while one is settling). The
    /// player saves `heldPosition` as watch progress when it closes, so a
    /// burst left unfinished saves where the picture last was, never a
    /// target nobody saw; a recovery inside the lifetime resumes at the
    /// newest target.
    @Test func aBurstOfSkipsLeftUnfinishedSavesTheLastConfirmedPositionAndRemembersTheNewestTarget() throws {
        let owner = identity()
        var hold = PlayerSeekCheckpoint()
        // Three skips of ten seconds from 100. Each press begins from the position the checkpoint holds.
        // (A mutating call is bound to a local before `#require` sees it.)
        let firstBegun = hold.begin(owner: owner, from: 100, to: 110)
        let first = try #require(firstBegun)
        let secondBegun = hold.begin(owner: owner, from: hold.heldPosition(for: owner) ?? 110, to: 120)
        let second = try #require(secondBegun)
        let thirdBegun = hold.begin(owner: owner, from: hold.heldPosition(for: owner) ?? 120, to: 130)
        let third = try #require(thirdBegun)
        #expect(third.retainedPosition == 100)
        // The session answers the replaced targets as not finished; those requests are no longer the pending one.
        hold.resolve(first, owner: owner, acknowledgedPosition: nil, tolerance: 0.05)
        hold.resolve(second, owner: owner, acknowledgedPosition: nil, tolerance: 0.05)
        #expect(!hold.needsPositionConfirmation(for: owner))
        // The player closes before the last target lands.
        #expect(hold.heldPosition(for: owner) == 100, "saved progress is the last confirmed position")
        #expect(hold.unreachedTarget(for: owner) == 130, "a recovery resumes at the newest target")
        // Had it landed, the clock would have had authority again.
        hold.resolve(third, owner: owner, acknowledgedPosition: 130.02, tolerance: 0.05)
        #expect(hold.heldPosition(for: owner) == nil)
    }

    #if os(visionOS)
    /// The opening is still running for a moment after the film shows and its
    /// controls work. How long depends on the machine: a fresh test process
    /// showed it on candidate 90, a warm one did not. So every order is forced
    /// here: a skip once the opening has ended, one while it is held just
    /// before it waits for proof that the film progresses, and one after it has
    /// reported ready, while it waits for the viewer's room.
    @MainActor @Test(arguments: [SkippedFilm.Hold?.none, .opening, .room])
    fileprivate func reconnectAfterASeekReadFailsStartsAtTheUnlandedTarget(whileHeldAt stage: SkippedFilm.Hold?) async throws {
        let film = try await SkippedFilm(holding: stage.map { [$0, .reconnect] } ?? [])
        defer { film.close() }
        try #require(await film.waitForStart())
        #expect(film.steps.withLock { $0.openingsEnded } == (stage == nil ? 1 : 0))
        let origin = film.engine.currentTime
        try #require(origin < PlayerMidPlaybackRecovery.minimumPlayedSeconds)
        let target = origin + 10
        let expected = film.dropNextRead(at: target)
        try #require(film.host.activate("Forward 10 seconds"))
        if let stage { try await expectTheRetiredOpeningStaysSilent(film, heldAt: stage) }
        var showedFailure = false
        let resumed = await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(10)) {
            if film.engine.playbackState == .failed { showedFailure = true }
            return film.reads.withLock { $0.recovered } && !film.engine.isReconnecting &&
                film.engine.isPlaying && film.engine.playbackState == .playing
        }
        let result = film.reads.withLock { $0 }
        #expect(result.dropped == [expected])
        #expect(result.recovered && !film.engine.isReconnecting)
        try #require(resumed)
        #expect(!showedFailure, "the viewer never sees the failure screen")
        #expect(film.engine.currentTime >= target - 0.2 && film.engine.currentTime < target + 1)
        #expect(film.app.activePlayerSession?.id == film.request.id)
        #expect(film.engine.isPlaybackRequested && !film.engine.hasPlaybackEnded)
        let steps = film.steps.withLock { $0 }
        #expect(steps.reconnects == 1 && steps.stops.count == 1 && steps.roomOpenings == 0, "\(steps)")
    }

    /// The connection drops at a skip and the reopening takes as long as the
    /// test holds it. The viewer keeps the picture that was on screen, sees one
    /// quiet mark, and never the card or the state of a first opening. Then the
    /// first new picture takes its place.
    @MainActor @Test func aReconnectKeepsTheLastPictureUntilTheFirstNewOne() async throws {
        let film = try await SkippedFilm(holding: [.reconnect])
        defer { film.close() }
        try #require(await film.waitForStart())
        let target = film.engine.currentTime + 10
        let duration = film.engine.duration
        _ = film.dropNextRead(at: target)
        try #require(film.host.activate("Forward 10 seconds"))
        let old = try #require(film.surfaces.first)
        let last = try await film.lastPictureBeforeTheReconnect()
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(2)) {
            film.engine.playbackState == .buffering && film.host.accessibleText().contains { $0.contains(PlayerReconnect.title) }
        }, "state \(film.engine.playbackState), text \(film.host.accessibleText())")
        #expect(film.surfaces == [old] && film.picture(on: old) == last)
        #expect(!film.showsOpeningCard && !film.engine.isPlaying)
        #expect(film.engine.duration == duration, "the timeline keeps its length")
        // A press on Subtitles here opened the full list over the dock.
        #expect(film.subtitlesWaits == PlayerReconnect.reason, "Subtitles during the reconnect")
        film.release(.reconnect)
        var lostPicture = false, showedOpening = false, states: Set<PlayerPlaybackState> = []
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(10)) {
            // The upper surface is what the viewer sees.
            if film.surfaces.last.map({ film.picture(on: $0) == nil }) ?? true { lostPicture = true }
            if film.showsOpeningCard { showedOpening = true }
            states.insert(film.engine.playbackState)
            return film.engine.isPlaying && film.engine.playbackState == .playing && film.surfaces.count == 1
                && film.surfaces.first !== old
        })
        #expect(!lostPicture && !showedOpening)
        #expect(states.isDisjoint(with: [.preparing, .failed]), "\(states)")
        #expect(!film.host.accessibleText().contains { $0.contains(PlayerReconnect.title) })
        #expect(film.engine.currentTime >= target - 0.2 && film.engine.currentTime < target + 1)
        #expect(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(4)) {
            film.subtitlesWaits == ""
        }, "Subtitles still waits though the film plays on")
    }

    /// The closed film's layer still draws its picture. Asking the renderer is
    /// not enough: it reports the last picture after it was removed as well.
    /// So the layer is drawn here, over green, and again with its picture
    /// removed. The film is blue there, and the simulator draws that as red.
    @MainActor @Test func theClosedFilmStillDrawsItsLastPicture() async throws {
        let film = try await SkippedFilm(holding: [.reconnect])
        defer { film.close() }
        try #require(await film.waitForStart())
        _ = film.dropNextRead(at: film.engine.currentTime + 10)
        try #require(film.host.activate("Forward 10 seconds"))
        _ = try await film.lastPictureBeforeTheReconnect()
        let surface = try #require(film.surfaces.last)
        let layer = try #require(surface.layer.sublayers?.compactMap { $0 as? AVSampleBufferDisplayLayer }.first)
        layer.removeFromSuperlayer()
        let kept = try await SkippedFilm.drawn(layer)
        await withCheckedContinuation { done in
            layer.sampleBufferRenderer.flush(removingDisplayedImage: true) { done.resume() }
        }
        let removed = try await SkippedFilm.drawn(layer)
        #expect(!kept.isGreen, "the picture stays when the film is closed: \(kept), then \(removed)")
        #expect(removed.isGreen, "the measure notices a removed picture: \(kept), then \(removed)")
    }

    /// Paused while the link is renewed, or while the new session is opening
    /// the file (Pause closes it then): the picture stays, a skip is refused,
    /// and Play goes on where the reconnect was going, in the first case with
    /// no opening of its own beside the reconnect's.
    @MainActor @Test(arguments: [SkippedFilm.Hold.reconnect, .file])
    fileprivate func aPauseDuringTheReconnectKeepsThePictureAndThePlace(_ stage: SkippedFilm.Hold) async throws {
        let film = try await SkippedFilm(holding: [stage])
        defer { film.close() }
        try #require(await film.waitForStart())
        let target = film.engine.currentTime + 10
        _ = film.dropNextRead(at: target)
        try #require(film.host.activate("Forward 10 seconds"))
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(10)) {
            film.steps.withLock { stage == .reconnect ? $0.reconnects == 1 : $0.fileReads > 0 }
        })
        try #require(film.host.activate("Pause"))
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { film.playButton != nil })
        #expect(!film.engine.isPlaybackRequested && !film.engine.isPlaying)
        #expect(film.surfaces.last.flatMap { film.picture(on: $0) } != nil && !film.showsOpeningCard)
        film.expectSkipsAreRefused()
        let place = film.engine.currentTime
        try #require(film.pressPlay())
        if stage == .reconnect {
            film.host.rootView.layoutIfNeeded()
            #expect(film.engine.isPlaybackRequested && film.engine.playbackState == .buffering)
        }
        film.release(stage)
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(10)) {
            film.engine.isPlaying && film.engine.playbackState == .playing && film.surfaces.count == 1
        })
        let openings = film.steps.withLock { $0.openingsStarted }
        #expect(openings == (stage == .reconnect ? 2 : 3), "\(openings) openings")
        #expect(abs(place - target) < 0.2)
        #expect(film.engine.currentTime >= place - 0.6 && film.engine.currentTime < place + 2)
    }

    /// Reopened while paused, the film has not played in its new session. A skip
    /// then left the player waiting for a film that stood where it should, and
    /// 18 seconds later the failure screen took its place (F29). Without the
    /// skip the same could happen, but only when two calls met in one order.
    @MainActor @Test(arguments: [true, false])
    func aFilmReopenedPausedStandsWhereItIsLeft(skips: Bool) async throws {
        let film = try await SkippedFilm(holding: [.reconnect])
        defer { film.close() }
        try #require(await film.waitForStart())
        _ = film.dropNextRead(at: film.engine.currentTime + 10)
        try #require(film.host.activate("Forward 10 seconds"))
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(10)) { film.steps.withLock { $0.reconnects } == 1 })
        try #require(film.host.activate("Pause"))
        film.release(.reconnect)
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(10)) {
            !film.engine.isReconnecting && film.surfaces.count == 1 && film.wait(of: ["Back 10 seconds"]) == ""
        }, "\(film.host.accessibleText())")
        #expect(!film.engine.isPlaybackRequested && !film.engine.isPlaying)
        if skips { try #require(film.host.activate("Back 10 seconds")) }
        let place = film.engine.currentTime, openings = film.steps.withLock { $0.openingsStarted }
        let lost = await SwiftUIViewDiagnosticHost.waitUntil(
            timeout: .seconds(PlayerViewStatePolicy.midPlaybackRebufferTimeoutSeconds + 5)) {
            film.engine.playbackState == .failed || film.steps.withLock { $0.openingsStarted } > openings
        }
        #expect(!lost, "\(film.engine.playbackState) at \(film.engine.currentTime): \(film.host.accessibleText())")
        #expect(!film.engine.isBuffering && film.engine.playbackState == .playing, "it waits for nothing: \(film.engine.playbackState)")
        #expect(!film.engine.isPlaybackRequested && abs(film.engine.currentTime - place) < 0.2, "\(film.engine.currentTime), left at \(place)")
        try #require(film.pressPlay())
        #expect(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(10)) {
            film.engine.isPlaying && film.engine.playbackState == .playing && film.engine.currentTime > place + 1
        }, "\(film.engine.playbackState) at \(film.engine.currentTime)")
        #expect(film.engine.currentTime < place + 3)
    }

    /// The pause card shows only on a film that is not loading. A skip, or a decoder the system took back while the
    /// headset was off, left a paused film "loading" until Play. So did a pause by the system while the film was loading;
    /// that one gets no card, as it is not the viewer's.
    @MainActor @Test(arguments: PausedWhileLoading.allCases)
    func aPausedFilmIsPausedAgainOnceItStands(way: PausedWhileLoading) async throws {
        let film = try await SkippedFilm(.wholeFilm)
        defer { film.close() }
        try #require(await film.waitForStart())
        if way != .bySystem {
            try #require(film.host.activate("Pause"))
            try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(5)) {
                !film.engine.isPlaying && film.engine.playbackState == .playing
            }, "\(film.engine.playbackState)")
        }
        let place = film.engine.currentTime
        if way == .skipped {
            try #require(film.host.activate("Forward 30 seconds"))
            try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(10)) { film.engine.currentTime > place + 29 })
        } else {
            let session = try #require(film.engine.picturePresentation.formatOwner), player = session.engine
            let flush = player.flushVideo
            var isLost = true, delay = 0.5
            player.mayDecode = { true }
            player.rendererTrouble = { _ in isLost ? .needsFlush("Operation Interrupted") : .none }
            player.flushVideo = { renderer, done in
                isLost = false
                let wait = delay
                flush(renderer) { DispatchQueue.main.asyncAfter(deadline: .now() + wait) { done() } }
            }
            try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(5)) { film.engine.playbackState == .buffering })
            // The page also reads the clock four times a second. A look between the film standing still and the session
            // saying so ends the loading by luck. Three rounds of different length do not all meet one.
            while way == .bySystem {
                session.pause()
                try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(5)) { session.state == .paused }, "\(session.state)")
                #expect(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(2)) {
                    film.engine.playbackState == .playing && !film.engine.isBuffering
                }, "after \(delay) s: \(film.engine.playbackState)")
                guard delay < 0.65 else { break }
                delay += 0.1
                // The next loss is a new one only once the decoder counts as back.
                try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(10)) { !player.isWaitingForDecoder })
                let stood = film.engine.currentTime
                session.play()
                try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(10)) {
                    film.engine.isPlaying && film.engine.isPlaybackRequested && film.engine.playbackState == .playing
                        && film.engine.currentTime > stood + 0.5
                }, "\(film.engine.playbackState) at \(film.engine.currentTime)")
                isLost = true
                try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(5)) { film.engine.playbackState == .buffering })
            }
        }
        // The clock names the new place at once; the phase follows.
        try await Task.sleep(for: .seconds(2))
        #expect(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(10)) {
            film.engine.playbackState == .playing && !film.engine.isBuffering
        }, "\(film.engine.playbackState)")
        #expect(!film.engine.isPlaying && !film.engine.isPlaybackRequested)
        let hasCard = await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(3)) { film.button("Resume") != nil }
        #expect(hasCard == (way != .bySystem), "the pause card: \(film.host.accessibleText())")
    }

    enum PausedWhileLoading: CaseIterable { case skipped, lostDecoder, bySystem }

    /// Until the film plays on there is no film to skip in: while the link is
    /// renewed, and while the new session opens the file and does not know it
    /// yet. A skip then moved the clock and was lost. Now the
    /// buttons are off and say why, no way to skip moves the clock, and the
    /// film goes on where it dropped. Then a skip works again.
    @MainActor @Test(arguments: [SkippedFilm.Hold.reconnect, .file])
    fileprivate func aSkipDuringTheReconnectIsRefused(_ stage: SkippedFilm.Hold) async throws {
        let film = try await SkippedFilm(holding: [stage])
        defer { film.close() }
        try #require(await film.waitForStart())
        let target = film.engine.currentTime + 10
        _ = film.dropNextRead(at: target)
        try #require(film.host.activate("Forward 10 seconds"))
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(10)) {
            film.steps.withLock { stage == .reconnect ? $0.reconnects == 1 : $0.fileReads > 0 }
        })
        #expect(film.surfaces.last.flatMap { film.picture(on: $0) } != nil)
        let place = film.engine.currentTime
        #expect(abs(place - target) < 0.2)
        film.expectSkipsAreRefused()
        film.release(stage)
        var fellBack = false
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(10)) {
            if film.engine.currentTime < place - 0.6 { fellBack = true }
            return film.engine.isPlaying && film.engine.playbackState == .playing && film.surfaces.count == 1
                && !film.engine.isReconnecting
        })
        #expect(!fellBack && film.engine.currentTime < place + 2, "\(film.engine.currentTime)")
        #expect(film.steps.withLock { $0.openingsStarted } == 2)
        let here = film.engine.currentTime
        try #require(film.host.activate("Back 10 seconds"))
        #expect(film.engine.currentTime < here - 8, "skips are back")
    }

    /// The first new picture is not a film that plays on: a film that stalls
    /// there is opened again at the place of the drop, and a skip made in that
    /// moment was undone seconds later. So it is refused, in the very call that
    /// shows the picture, and one after the film plays on is taken. The room's
    /// buttons act at once; the window's wait for the next layout. The room's
    /// timeline asks for a time and passes no button's check.
    @MainActor @Test func aSkipAtTheFirstNewPictureIsRefused() async throws {
        let film = try await SkippedFilm()
        defer { film.close() }
        try #require(await film.waitForStart())
        film.app.isImmersiveSpaceOpen = true
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(5)) { film.app.activeVideoRenderer != nil })
        var places: [TimeInterval] = []
        film.newPicture.act = {
            places.append(film.engine.currentTime)
            for button in [Notification.Name.immersiveControlSeekBack, .immersiveControlSeekForward] {
                NotificationCenter.default.post(name: button, object: nil)
                places.append(film.engine.currentTime)
            }
            film.skipInTheRoom(to: 3)
            places.append(film.engine.currentTime)
        }
        let target = film.engine.currentTime + 10
        _ = film.dropNextRead(at: target)
        NotificationCenter.default.post(name: .immersiveControlSeekForward, object: nil)
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(10)) {
            !places.isEmpty && !film.engine.isReconnecting && film.engine.isPlaying && film.engine.playbackState == .playing
        })
        #expect(places.count == 4 && Set(places).count == 1, "the clock went \(places)")
        #expect(film.engine.currentTime >= target - 0.2 && film.engine.currentTime < target + 2)
        #expect(film.steps.withLock { $0.openingsStarted } == 2)
        let here = film.engine.currentTime
        NotificationCenter.default.post(name: .immersiveControlSeekBack, object: nil)
        #expect(film.engine.currentTime < here - 8, "skips are back")
        film.skipInTheRoom(to: 3)
        #expect(film.engine.currentTime == 3, "and the timeline")
        film.app.isImmersiveSpaceOpen = false
    }

    /// A skip to the last moment drops, and the film reopens two seconds before
    /// its end, at 14. Its pictures end just after that, so it ends before it has
    /// played on. That ends the reconnect too: Repeat, Replay, and Back with
    /// Play go on from their own place, and the start watchdog (8 seconds)
    /// does not open the film near its end again. An answer about the next
    /// episode that comes after such an end still offers it.
    /// `endsFirst`: a slow opening looks at the film only after it has ended.
    @MainActor @Test(arguments: AfterTheEnd.allCases, [false, true])
    fileprivate func aReconnectThatReachesTheEndLeavesTheFilmUsable(_ next: AfterTheEnd, endsFirst: Bool) async throws {
        var holding: Set<SkippedFilm.Hold> = next == .nextEpisode ? [.nextEpisode] : []
        if endsFirst { holding.insert(.reopening) }
        let film = try await SkippedFilm(next == .nextEpisode ? .episodeEndsJustAfterFourteen : .endsJustAfterFourteen, holding: holding)
        defer { film.close() }
        try #require(await film.waitForStart())
        if next == .repeats { film.engine.transportTools.repeatTitle() }
        film.app.isImmersiveSpaceOpen = true
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(5)) { film.app.activeVideoRenderer != nil })
        let last = film.engine.duration - 0.1
        _ = film.dropNextRead(at: last)
        film.skipInTheRoom(to: last)
        if endsFirst {
            try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(10)) {
                film.steps.withLock { $0.openings } == 2
                    && film.engine.picturePresentation.formatOwner?.decoderState == .playedToTheEnd
            }, "\(film.steps.withLock { $0 })")
            film.release(.reopening)
        }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(10)) {
            film.steps.withLock { $0.reconnects == 1 && !$0.ends.isEmpty && (!endsFirst || $0.openingsEnded == 2) }
        }, "\(film.steps.withLock { $0 })")
        #expect(!film.engine.isReconnecting && film.engine.playbackState != .failed)
        if next != .repeats {
            #expect(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(2)) { film.engine.playbackState == .playing },
                    "an ended film is not loading: \(film.engine.playbackState)")
        }
        if next != .repeats { #expect(film.engine.hasPlaybackEnded) }
        if next == .backAndPlay {
            NotificationCenter.default.post(name: .immersiveControlSeekBack, object: nil)
            #expect(!film.engine.hasPlaybackEnded)
        }
        film.app.isImmersiveSpaceOpen = false
        film.host.rootView.layoutIfNeeded()
        let place: TimeInterval
        switch next {
        case .repeats: place = 0
        case .replay:
            place = 0
            try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(5)) { film.host.activate("Replay") }, "\(film.host.accessibleText())")
        case .backAndPlay:
            place = film.engine.currentTime
            #expect(place > 3.9 && place < 4.3, "\(place)")
            try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(5)) { film.pressPlay() }, "\(film.host.accessibleText())")
        case .nextEpisode:
            func offersNext() -> Bool { film.host.accessibleText().contains { $0.localizedCaseInsensitiveContains("up next") } }
            #expect(!offersNext(), "the answer is still out")
            film.release(.nextEpisode)
            #expect(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(5)) { offersNext() }, "\(film.host.accessibleText())")
            return
        }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(5)) {
            film.engine.isPlaying && !film.engine.hasPlaybackEnded && film.engine.currentTime < place + 2
        }, "at \(film.engine.currentTime)")
        // At a quarter of the speed nine seconds are two and a quarter of film.
        let undone = await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(9)) {
            film.engine.isReconnecting || film.engine.playbackState == .failed || film.engine.hasPlaybackEnded
                || film.steps.withLock { $0.openingsStarted } > 2
                || film.engine.currentTime < place - 0.2 || film.engine.currentTime > place + 5
        }
        #expect(!undone, "at \(film.engine.currentTime), \(film.engine.playbackState), \(film.steps.withLock { $0 })")
        #expect(film.engine.isPlaying && film.engine.currentTime > place + 1, "\(film.engine.currentTime)")
    }

    /// A copy of a few seconds that ends while it is first being opened may be a broken one. It does not count as a film that
    /// was watched: the opening goes on to its next engine or copy, and here, where there is none, says that it failed.
    @MainActor @Test func aVeryShortCopyThatEndsInItsOpeningIsNotAFinishedFilm() async throws {
        let film = try await SkippedFilm(.init(stop: nil, isFallback: false, speed: 3), holding: [.opening])
        defer { film.close() }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(20)) {
            film.steps.withLock { $0.openings } == 1
                && film.engine.picturePresentation.formatOwner?.decoderState == .playedToTheEnd
        }, "\(film.steps.withLock { $0 })")
        film.release(.opening)
        #expect(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(10)) {
            film.engine.playbackState == .failed && !film.engine.hasPlaybackEnded
        }, "\(film.engine.playbackState), \(film.steps.withLock { $0 })")
    }

    /// What follows a film that ended while it was being reopened.
    fileprivate enum AfterTheEnd: CaseIterable { case repeats, replay, backAndPlay, nextEpisode }

    /// F43: a call begins while a jump still loads. The film stays paused when the jump lands, and goes on after the call.
    @MainActor @Test func aCallDuringAJumpKeepsTheFilmPaused() async throws {
        let film = try await SkippedFilm(.wholeFilm)
        defer { film.close() }
        try #require(await film.waitForStart())
        let session = try #require(film.engine.picturePresentation.formatOwner)
        var stateAtTheCall: VPPlaybackSession.State?
        session.onSeekSent = { [weak session] _ in
            // Right after the jump was sent, before any of it can have been read.
            Task { @MainActor in
                guard stateAtTheCall == nil else { return }
                stateAtTheCall = session?.state
                session?.interruptionBegan()
            }
        }
        try #require(film.host.activate("Forward 30 seconds"))
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(10)) {
            stateAtTheCall != nil && session.state != .seeking && !film.engine.isPlaying
        }, "\(session.state)")
        #expect(stateAtTheCall == .seeking)
        #expect(await !SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(2)) { session.isPlaying || film.engine.isPlaying },
                "the film plays during the call")
        #expect(film.engine.currentTime >= 29, "the jump has landed: \(film.engine.currentTime)")
        session.interruptionEnded(shouldResume: true)
        #expect(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(5)) { session.isPlaying && film.engine.isPlaying },
                "it goes on after the call: \(session.state)")
    }

    /// Locked controls and a film that fails: the failure screen, no Unlock
    /// button, and Try Again opens the film with its controls. Also when the
    /// failure ends a reconnect, which keeps the lock until then.
    /// Replaces the source check in PlayerControlLockTests.
    @MainActor @Test(arguments: [false, true])
    func aFailureUnlocksTheControls(endsAReconnect: Bool) async throws {
        let film = try await SkippedFilm(endsAReconnect ? .slowlyLosesASkip : .stopping[0], holding: endsAReconnect ? [.reconnect] : [])
        defer { film.close() }
        try #require(await film.waitForStart())
        try await film.lockControls()
        if endsAReconnect {
            _ = film.dropNextRead(at: film.engine.currentTime + 10, andEveryLaterOne: true)
            // The dock is locked away. The room's button still skips.
            film.app.isImmersiveSpaceOpen = true
            NotificationCenter.default.post(name: .immersiveControlSeekForward, object: nil)
            film.app.isImmersiveSpaceOpen = false
            try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(10)) { film.steps.withLock { $0.reconnects } == 1 })
            film.host.rootView.layoutIfNeeded()
            #expect(film.showsUnlock && film.engine.isReconnecting, "a reconnect keeps the lock")
            film.release(.reconnect)
        }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(30)) { film.engine.playbackState == .failed })
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { film.host.accessibleText().contains { $0.hasPrefix("Try Again") } },
                     "\(film.host.accessibleText())")
        #expect(!film.showsUnlock && !film.engine.isReconnecting)
        film.reads.withLock { $0.refusesTarget = false; $0.targetRange = nil }
        try #require(film.host.activate("Try Again"))
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { film.engine.playbackState != .failed })
        var showedUnlock = false
        // The film that stops for good soon stops again; the other plays on.
        let opened = await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(15)) {
            if film.showsUnlock { showedUnlock = true }
            return film.engine.isPlaying && film.host.accessibleText().contains("Forward 10 seconds")
        }
        #expect(!showedUnlock)
        if endsAReconnect { #expect(opened, "\(film.host.accessibleText())") }
    }

    /// "Resume watching?" stands alone: the card of an opening is not shown
    /// with it. After the answer the film plays from the saved place.
    /// Replaces the source check in PlayerViewDeepContractTests. With a
    /// reconnect there is no card either, see
    /// `aReconnectKeepsTheLastPictureUntilTheFirstNewOne`, and a failure that
    /// ends one shows it, see `aFailureUnlocksTheControls`.
    @MainActor @Test func theResumeQuestionShowsNoOpeningCard() async throws {
        // What to look for: the card as the player draws it.
        let card = PlayerStartupStateOverlayView(playbackState: .preparing, title: "Opening video", message: nil, hasPlayedOnce: false,
                                                 hasNextStream: false, onRetry: {}, onTryNextStream: {}, onClose: {})
        #expect(SwiftUIViewDiagnosticHost.accessibleText(card).contains { $0.contains("Opening video") })
        let film = try await SkippedFilm(.wholeFilm, asksToResumeAt: 60)
        defer { film.close() }
        func asks() -> Bool { film.host.accessibleText().contains { $0.contains("Resume watching?") } }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(10)) { asks() }, "\(film.host.accessibleText())")
        #expect(film.engine.playbackState == .preparing, "without the question this is where the card stands")
        #expect(await SwiftUIViewDiagnosticHost.waitUntil { !film.showsOpeningCard }, "\(film.host.accessibleText())")
        try await Task.sleep(for: .milliseconds(300))
        film.host.rootView.layoutIfNeeded()
        #expect(asks() && !film.showsOpeningCard)
        let resume = SwiftUIViewDiagnosticHost.elements(film.host.rootView).first {
            $0.accessibilityLabel == "Resume" && $0.accessibilityTraits.contains(.button)
        }
        try #require(resume?.accessibilityActivate() == true)
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(10)) {
            film.engine.isPlaying && film.engine.currentTime >= 60
        })
        #expect(!asks() && film.engine.currentTime < 70)
    }

    /// Close with Apple's player: its picture leaves the window at once,
    /// before the player behind it is released, and no other surface takes its
    /// place while the window is still there.
    /// Replaces the source check in NativeApplePlayerPresentationTests. For
    /// VPStudio Player see `closeDuringAReconnectOpensNothingAfterwards`.
    @MainActor @Test func closingApplesPlayerLeavesNoPictureInTheWindow() async throws {
        let film = try await SkippedFilm(.applesFilm)
        defer { film.close() }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(10)) {
            film.app.activeAVPlayer != nil && film.engine.isPlaying && !film.applesSurfaces.isEmpty
                && film.host.accessibleText().contains("Close player")
        }, "\(film.host.accessibleText())")
        film.expectsClose()
        try #require(film.host.activate("Close player"))
        film.host.rootView.layoutIfNeeded()
        #expect(film.applesSurfaces.isEmpty, "\(film.applesSurfaces)")
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(10)) { film.closes == 1 && film.app.activeAVPlayer == nil })
        try await Task.sleep(for: .milliseconds(600))
        film.host.rootView.layoutIfNeeded()
        #expect(film.applesSurfaces.isEmpty && film.closes == 1, "\(film.applesSurfaces)")
    }

    /// Close during a reconnect: the player closes once, the picture goes, and
    /// the renewal that was still out opens nothing when it comes back.
    @MainActor @Test func closeDuringAReconnectOpensNothingAfterwards() async throws {
        let film = try await SkippedFilm(holding: [.reconnect])
        defer { film.close() }
        try #require(await film.waitForStart())
        _ = film.dropNextRead(at: film.engine.currentTime + 10)
        try #require(film.host.activate("Forward 10 seconds"))
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(10)) {
            film.steps.withLock { $0.reconnects } == 1
        })
        film.expectsClose()
        try #require(film.host.activate("Close player"))
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(10)) { film.closes == 1 && film.surfaces.isEmpty })
        film.release(.reconnect)
        try await Task.sleep(for: .milliseconds(600))
        #expect(film.closes == 1 && film.surfaces.isEmpty && !film.engine.isReconnecting)
        #expect(film.steps.withLock { $0.openingsStarted } == 1)
        #expect(!film.host.accessibleText().contains { $0.contains(PlayerReconnect.title) })
    }

    @Test func theReconnectMarkStaysUntilTheFilmPlays() {
        #expect(PlayerReconnect.showsMark(holdsPicture: true, state: .buffering, playRequested: true))
        #expect(PlayerReconnect.showsMark(holdsPicture: false, state: .buffering, playRequested: true),
                "the link stalls right after the first new picture")
        #expect(!PlayerReconnect.showsMark(holdsPicture: false, state: .playing, playRequested: true))
        for held in [true, false] {
            #expect(!PlayerReconnect.showsMark(holdsPicture: held, state: .buffering, playRequested: false), "paused")
        }
    }

    /// While the link is renewed the film has no session. Play must not start
    /// one of its own then, however often it is pressed: the opening that
    /// follows the renewal is the only one, and it plays.
    @MainActor @Test func playDuringTheRenewalStartsNoOpeningOfItsOwn() async throws {
        let film = try await SkippedFilm(holding: [.reconnect])
        defer { film.close() }
        try #require(await film.waitForStart())
        let target = film.engine.currentTime + 10
        _ = film.dropNextRead(at: target)
        try #require(film.host.activate("Forward 10 seconds"))
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(10)) {
            film.steps.withLock { $0.reconnects } == 1
        })
        for press in 1...2 {
            for (button, next) in [("Pause", "Play"), ("Play", "Pause")] {
                try #require(film.press(button), "\(button), \(press)")
                try #require(await SwiftUIViewDiagnosticHost.waitUntil { film.button(next) != nil }, "\(next) after \(button), \(press)")
            }
            // Reported in the press itself, so there is nothing to wait for.
            #expect(film.steps.withLock { $0.openingsStarted } == 1, "press \(press)")
            #expect(film.engine.isPlaybackRequested && film.engine.playbackState == .buffering)
        }
        film.release(.reconnect)
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(10)) {
            film.engine.isPlaying && film.engine.playbackState == .playing && film.surfaces.count == 1
        })
        #expect(film.steps.withLock { $0.openingsStarted } == 2 && film.steps.withLock { $0.reconnects } == 1)
        #expect(film.engine.currentTime >= target - 0.2 && film.engine.currentTime < target + 1)
    }

    /// Paused while the link was renewed, the film is reopened paused. A Play
    /// before its first new picture is that opening's: it starts no other one,
    /// and the film plays.
    @MainActor @Test func playWhileThePausedFilmIsReopenedIsTaken() async throws {
        let film = try await SkippedFilm(holding: [.reconnect, .file])
        defer { film.close() }
        try #require(await film.waitForStart())
        let target = film.engine.currentTime + 10
        _ = film.dropNextRead(at: target)
        try #require(film.press("Forward 10 seconds"))
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(10)) {
            film.steps.withLock { $0.reconnects } == 1
        })
        try #require(film.press("Pause"))
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { film.playButton != nil })
        film.release(.reconnect)
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(10)) {
            film.steps.withLock { $0.fileReads } > 0
        })
        #expect(!film.engine.isPlaybackRequested)
        try #require(film.pressPlay())
        film.host.rootView.layoutIfNeeded()
        #expect(film.engine.isPlaybackRequested)
        film.release(.file)
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(10)) {
            film.engine.isPlaying && film.engine.playbackState == .playing && film.surfaces.count == 1
        })
        #expect(film.steps.withLock { $0.openingsStarted } == 2)
        #expect(film.engine.currentTime >= target - 0.6 && film.engine.currentTime < target + 2)
    }

    /// Paused, then another version chosen: it opens paused. A Play before it
    /// is ready is that opening's, and the version plays. Without a session
    /// the press used to be lost, as during a reconnect.
    @MainActor @Test func playWhileAnotherVersionOpensPausedIsTaken() async throws {
        let film = try await SkippedFilm(.twoVersions, holding: [.version])
        defer { film.close() }
        try #require(await film.waitForStart())
        let other = try #require(film.otherVersion)
        try #require(film.press("Pause"))
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { film.playButton != nil })
        try #require(film.press("Versions"), "\(film.host.accessibleText())")
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(4)) {
            film.host.menuText().contains { $0.contains(other) }
        }, "\(film.host.menuText())")
        try #require(film.host.activateMenu(containing: other), "\(film.host.menuText())")
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(10)) {
            film.steps.withLock { $0.versions } == 1 && film.playButton != nil
        }, "\(film.steps.withLock { $0 }), \(film.host.menuText())")
        #expect(!film.engine.isPlaybackRequested)
        try #require(film.pressPlay())
        film.host.rootView.layoutIfNeeded()
        #expect(film.engine.isPlaybackRequested)
        film.release(.version)
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(10)) {
            film.app.activeAVPlayer != nil && film.engine.isPlaying && film.engine.playbackState == .playing
        }, "\(film.host.accessibleText())")
        #expect(film.steps.withLock { $0.openingsStarted == 2 && $0.versions == 1 })
    }

    /// The same paused opening: the dock stays, and until the version is ready there is no film to
    /// choose a subtitle for. A press on Subtitles opened the full list over the dock; it waits in
    /// its place, and works once the version is ready, still paused.
    @MainActor @Test func subtitlesWaitsWhileAnotherVersionOpensPaused() async throws {
        let film = try await SkippedFilm(.twoVersions, holding: [.version])
        defer { film.close() }
        try #require(await film.waitForStart())
        let other = try #require(film.otherVersion)
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(4)) { film.subtitlesWaits == "" }, "no Subtitles to press")
        try #require(film.press("Pause"))
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { film.playButton != nil })
        try #require(film.press("Versions"), "\(film.host.accessibleText())")
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(4)) {
            film.host.menuText().contains { $0.contains(other) }
        }, "\(film.host.menuText())")
        try #require(film.host.activateMenu(containing: other), "\(film.host.menuText())")
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(10)) {
            film.steps.withLock { $0.versions } == 1 && film.playButton != nil
        }, "\(film.steps.withLock { $0 }), \(film.host.menuText())")
        #expect(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(2)) { film.subtitlesWaits == "Getting ready" },
                "Subtitles while the version opens: \(film.subtitlesWaits ?? "not there")")
        #expect(film.engine.subtitlesWait == "Getting ready", "the room's says \(film.engine.subtitlesWait ?? "nothing")")
        film.release(.version)
        #expect(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(10)) { film.subtitlesWaits == "" },
                "Subtitles never came back: \(film.subtitlesWaits ?? "not there")")
        #expect(!film.engine.isPlaybackRequested, "the film started by itself")
    }

    /// The window's dock is back over an open room while another version opens there. What the room has too says so, what
    /// it has not says that, and Fit, which did nothing, waits with them. Play and then Pause before the first picture gives
    /// the opening up: both Subtitles then ask for Play. The engine's reset had cleared the room's.
    /// Jump keeps its place through all of it: the new version's row was laid out while the old film's answers still stood.
    @MainActor @Test(.timeLimit(.minutes(1))) func theDockOverAnOpenRoomSaysWhereEachControlIs() async throws {
        let film = try await SkippedFilm(.twoVersions, holding: [.version])
        defer { film.app.isImmersiveSpaceOpen = false; film.close() }
        try #require(await film.waitForStart())
        let fit = ["Fit window to video", "Free Resize", "Window fit"]
        #expect(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(4)) {
            film.wait(of: ["Jump to Time"]) == "" && film.wait(of: fit) == ""
        }, "with the film: Jump \(film.wait(of: ["Jump to Time"]) ?? "not there"), Fit \(film.wait(of: fit) ?? "not there")")
        let other = try #require(film.otherVersion)
        try #require(film.press("Pause"))
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { film.playButton != nil })
        try #require(film.press("Versions"), "\(film.host.accessibleText())")
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(4)) { film.host.menuText().contains { $0.contains(other) } })
        // Held where the new version's row is asked for and the old film still counts as played. The dock is drawn there,
        // and it keeps that row: a row without Jump would stay without it until the dock next hides.
        let cleared = film.steps.withLock { $0.held.insert(.clearing); return $0.clearings }
        try #require(film.host.activateMenu(containing: other), "\(film.host.menuText())")
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(10)) {
            film.steps.withLock { $0.clearings } == cleared + 1
        })
        // Jump cannot act in that moment: once it no longer takes a press, the dock has been drawn again.
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(4)) {
            film.host.rootView.layoutIfNeeded()
            return film.wait(of: ["Jump to Time"]) != ""
        }, "the dock was not drawn again")
        #expect(film.wait(of: ["Jump to Time"]) != nil, "Jump lost its place as the version was chosen")
        #expect(film.steps.withLock { $0.versions } == 0, "the opening was not held")
        film.release(.clearing)
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(10)) {
            film.steps.withLock { $0.versions } == 1 && film.playButton != nil
        })
        #expect(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(4)) { film.wait(of: ["Jump to Time"]) == "Getting ready" },
                "Jump while the version opens: \(film.wait(of: ["Jump to Time"]) ?? "not there")")
        film.app.isImmersiveSpaceOpen = true
        #expect(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(4)) { film.wait(of: ["Versions"]) == "Shown in the room" },
                "Versions: \(film.wait(of: ["Versions"]) ?? "not there")")
        #expect(film.wait(of: ["Jump to Time"]) == "Not available in a room", "Jump: \(film.wait(of: ["Jump to Time"]) ?? "not there")")
        #expect(film.wait(of: fit) == "Not available in a room", "Fit: \(film.wait(of: fit) ?? "not there")")
        #expect(film.subtitlesWaits == "Getting ready" && film.engine.subtitlesWait == "Getting ready",
                "dock \(film.subtitlesWaits ?? "nothing"), room \(film.engine.subtitlesWait ?? "nothing")")
        try #require(film.pressPlay())
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(4)) { film.button("Pause") != nil })
        try #require(film.press("Pause"))
        #expect(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(4)) {
            film.subtitlesWaits == "Press Play first" && film.engine.subtitlesWait == "Press Play first"
        }, "dock \(film.subtitlesWaits ?? "nothing"), room \(film.engine.subtitlesWait ?? "nothing")")
        film.release(.version)
    }

    /// A room's screen shows the film through its own renderer. A reconnect
    /// keeps that renderer, with the last picture on it, and the reopened film
    /// goes on in it: without one the VPStudio Cinema's screen is black and an
    /// imported room switches its screen off. Every frame of this film is
    /// different, so a picture that was not there before is the new session's.
    @MainActor @Test func aReconnectKeepsTheRoomsScreen() async throws {
        let film = try await SkippedFilm(holding: [.reconnect])
        defer { film.close() }
        try #require(await film.waitForStart())
        film.app.isImmersiveSpaceOpen = true
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(5)) {
            film.app.activeVideoRenderer != nil && film.roomPictures.withLock { !$0.isEmpty }
        })
        let screen = try #require(film.app.activeVideoRenderer)
        _ = film.dropNextRead(at: film.engine.currentTime + 10)
        NotificationCenter.default.post(name: .immersiveControlSeekForward, object: nil)
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(10)) {
            film.steps.withLock { $0.reconnects } == 1
        })
        film.host.rootView.layoutIfNeeded()
        #expect(film.app.activeVideoRenderer === screen)
        // The room's buttons and chapters can't skip in it either.
        let place = film.engine.currentTime
        for button in [Notification.Name.immersiveControlSeekBack, .immersiveControlSeekForward, .immersiveControlPreviousChapter] {
            NotificationCenter.default.post(name: button, object: nil)
        }
        film.host.rootView.layoutIfNeeded()
        #expect(film.engine.currentTime == place && film.engine.isReconnecting)
        #expect(film.engine.subtitlesWait == PlayerReconnect.reason, "the room's Subtitles would open a list without the film's tracks")
        let before = film.roomPictures.withLock { Set($0) }
        film.release(.reconnect)
        var changed = false
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(10)) {
            if film.app.activeVideoRenderer !== screen { changed = true }
            return film.engine.isPlaying && film.engine.playbackState == .playing && !film.engine.isReconnecting
        })
        let goesOn = await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(3)) {
            film.roomPictures.withLock { Set($0).subtracting(before).count > 2 }
        }
        #expect(goesOn, "the film goes on in the room: \(film.roomPictures.withLock { $0.count }) pictures, \(before.count) before")
        #expect(!changed && film.app.activeVideoRenderer === screen)
        #expect(film.engine.subtitlesWait == nil, "the room's Subtitles works again")
        film.app.isImmersiveSpaceOpen = false
        #expect(await SwiftUIViewDiagnosticHost.waitUntil { film.app.activeVideoRenderer == nil }, "a closed room lets go")
    }

    /// The reconnect is held where a slow link renewal would hold it, and the
    /// opening it retired is let go and runs to its end in that time. Left
    /// active, that opening goes on to wait for the closed film: it publishes
    /// its own state over "Reconnecting…", then its failure or its next engine.
    @MainActor private func expectTheRetiredOpeningStaysSilent(_ film: SkippedFilm, heldAt stage: SkippedFilm.Hold) async throws {
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(10)) {
            film.steps.withLock { $0.reconnects } == 1
        })
        #expect(film.steps.withLock { $0.openingsEnded } == 0)
        // From here on, another state can only be the retired opening's.
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(2)) {
            film.engine.playbackState == .buffering && !film.engine.isPlaying
        }, "state \(film.engine.playbackState), playing \(film.engine.isPlaying)")
        film.release(stage)
        var spoke = false
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(10)) {
            if film.engine.playbackState != .buffering || film.engine.isPlaying { spoke = true }
            return film.steps.withLock { $0.openingsEnded } == 1
        })
        film.host.rootView.layoutIfNeeded()
        #expect(!spoke && film.engine.playbackState == .buffering && !film.engine.isPlaying,
                "state \(film.engine.playbackState), playing \(film.engine.isPlaying)")
        #expect(film.steps.withLock { $0.openings } == 1, "no other engine or copy was tried")
        film.release(.reconnect)
    }

    /// Pictures show, the opening has not reported ready, and nobody skipped.
    /// The failure is the opening's: nothing is published over it while it is
    /// held, and once let go it finds the stopped film itself. What it does
    /// next is not shown here beyond its last step, the failure screen: these
    /// routes have one engine, and no other source is tried after pictures.
    @MainActor @Test(arguments: SkippedFilm.Copy.stopping)
    fileprivate func aStopBeforeReadyIsLeftToTheOpening(_ copy: SkippedFilm.Copy) async throws {
        let film = try await SkippedFilm(copy, holding: [.opening])
        defer { film.close() }
        // The stop may come at any time from here on: its place in the opening
        // is held, not timed.
        try #require(await film.waitForHold(.opening))
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(30)) { film.steps.withLock { !$0.stops.isEmpty } })
        #expect(film.engine.currentTime > 0, "pictures had shown")
        film.host.rootView.layoutIfNeeded()
        #expect(film.steps.withLock { $0.stops } == [.leaveToOpening])
        #expect(film.engine.playbackState != .failed && film.engine.isPlaybackRequested)
        film.release(.opening)
        #expect(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(10)) { film.engine.playbackState == .failed })
        let steps = film.steps.withLock { $0 }
        #expect(steps.openings == 1 && steps.openingsEnded == 1 && steps.reconnects == 0, "\(steps)")
        #expect(steps.roomRequests == 0, "it never reported ready: \(steps)")
    }

    /// The opening has reported ready and waits for the viewer's room, so
    /// nothing in it handles a failure. Under five seconds and without a skip
    /// the viewer gets the failure screen, and the opening ends without its
    /// room or another attempt.
    @MainActor @Test(arguments: SkippedFilm.Copy.stopping)
    fileprivate func aStopWhileTheRoomOpensShowsTheFailureAndNoRoom(_ copy: SkippedFilm.Copy) async throws {
        let film = try await SkippedFilm(copy, holding: [.room])
        defer { film.close() }
        try #require(await film.waitForHold(.room))
        try #require(film.steps.withLock { $0.stops.isEmpty && $0.openingsEnded == 0 })
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(30)) { film.engine.playbackState == .failed })
        try #require(film.engine.currentTime < PlayerMidPlaybackRecovery.minimumPlayedSeconds)
        #expect(film.steps.withLock { $0.stops } == [.showFailure])
        #expect(await SwiftUIViewDiagnosticHost.waitUntil {
            film.host.accessibleText().contains { $0.hasPrefix("Try Again") }
        }, "\(film.host.accessibleText())")
        film.release(.room)
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(10)) { film.steps.withLock { $0.openingsEnded } == 1 })
        film.host.rootView.layoutIfNeeded()
        let steps = film.steps.withLock { $0 }
        #expect(steps.roomRequests == 1 && steps.roomOpenings == 0, "\(steps)")
        #expect(steps.openings == 1 && steps.reconnects == 0, "\(steps)")
        #expect(film.engine.playbackState == .failed)
    }

    /// The control for the test above: the same held room does open when the
    /// film plays on.
    @MainActor @Test func theHeldRoomOpensWhenNothingStops() async throws {
        let film = try await SkippedFilm(holding: [.room])
        defer { film.close() }
        try #require(await film.waitForStart())
        film.release(.room)
        #expect(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(10)) { film.steps.withLock { $0.openingsEnded } == 1 })
        let steps = film.steps.withLock { $0 }
        #expect(steps.roomRequests == 1 && steps.roomOpenings == 1 && steps.stops.isEmpty, "\(steps)")
    }

    /// The film drops at the skip target again before the reconnect shows a
    /// picture. That failure is the new opening's: no second reconnect starts
    /// over it, and the viewer gets the failure screen.
    @MainActor @Test func aSecondFailureBeforeTheReconnectShowsAPictureEndsInTheFailureScreen() async throws {
        let film = try await SkippedFilm()
        defer { film.close() }
        try #require(await film.waitForStart())
        let target = film.engine.currentTime + 10
        let expected = film.dropNextRead(at: target, andEveryLaterOne: true)
        try #require(film.host.activate("Forward 10 seconds"))
        #expect(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(10)) { film.engine.playbackState == .failed })
        let result = film.reads.withLock { $0 }
        #expect(result.dropped.first == expected && result.dropped.count > 1 && result.recovered)
        #expect(film.steps.withLock { $0.reconnects } == 1)
        #expect(film.steps.withLock { $0.stops.last } == .leaveToOpening)
        #expect(await SwiftUIViewDiagnosticHost.waitUntil { film.surfaces.isEmpty }, "the held picture went with the reconnect")
        #expect(!film.host.accessibleText().contains { $0.contains(PlayerReconnect.title) })
    }

    /// Two reconnects per file, however far apart the drops are and however
    /// well each reconnect went. The third drop shows the failure.
    @MainActor @Test func aThirdDropOfTheSameFileShowsTheFailure() async throws {
        let film = try await SkippedFilm()
        defer { film.close() }
        try #require(await film.waitForStart())
        for (drop, button) in ["Forward 10 seconds", "Back 10 seconds", "Forward 10 seconds"].enumerated() {
            let target = film.engine.currentTime + (button.hasPrefix("Back") ? -10 : 10)
            let expected = film.dropNextRead(at: target)
            try #require(film.host.activate(button))
            guard drop < PlayerMidPlaybackRecovery.maximumRecoveries else {
                #expect(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(10)) {
                    film.engine.playbackState == .failed
                })
                #expect(film.reads.withLock { $0.dropped.last } == expected)
                break
            }
            // The next skip counts only after this picture has played on.
            try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(10)) {
                film.reads.withLock { $0.recovered } && !film.engine.isReconnecting
                    && film.engine.isPlaying && film.engine.playbackState == .playing
                    && film.engine.currentTime >= max(0, target) + 2 * PlayerViewStatePolicy.postStartProgressMinimumTime
            }, "drop \(drop + 1)")
            #expect(film.reads.withLock { $0.dropped.last } == expected)
        }
        #expect(film.reads.withLock { $0.dropped.count } == PlayerMidPlaybackRecovery.maximumRecoveries + 1)
        #expect(film.steps.withLock { $0.reconnects } == PlayerMidPlaybackRecovery.maximumRecoveries)
    }

    /// F12: from the first second to the very end. The film ends before the
    /// player has seen a position near the end: either the skip's picture was
    /// not noticed, or it was and no tick followed. The viewer asked for the
    /// end, so this is a finished film, not a copy that broke off.
    @MainActor @Test(arguments: [true, false])
    fileprivate func aSkipToTheVeryEndFinishesTheFilm(overlooked: Bool) async throws {
        let film = try await SkippedFilm(.wholeFilm)
        defer { film.close() }
        try #require(await film.waitForStart())
        let session = try #require(film.engine.picturePresentation.formatOwner)
        session.overlooksSeekPictures = overlooked
        session.onTimeChanged = nil
        try #require(film.engine.currentTime < 60, "the last position seen is far from the end")
        for _ in 0..<5 { try #require(film.host.activate("Forward 30 seconds")) }
        try #require(film.engine.currentTime >= film.engine.duration - 0.05)
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(15)) {
            film.engine.hasPlaybackEnded || film.engine.playbackState == .failed
        })
        film.host.rootView.layoutIfNeeded()
        let steps = film.steps.withLock { $0 }
        if overlooked { #expect(steps.ends == [true], "the end came before the skip was confirmed") }
        #expect(steps.ends.count == 1 && steps.stops.isEmpty, "\(steps)")
        #expect(film.engine.hasPlaybackEnded && film.engine.playbackState != .failed)
        #expect(!film.host.accessibleText().contains { $0.hasPrefix("Try Again") })
        let saved = try #require(await film.watched(), "saved at the end, not when the player closes")
        #expect(saved.isCompleted && saved.progress >= film.engine.duration - 0.1, "\(saved.progress)")
    }

    /// F32: the film ends after its skip was reported done and before the page has heard of that. The page's answer is
    /// "play", and the film started over from 0. Here the order is forced: the main queue, with the page's answer in it,
    /// waits while the player's own timer runs the film's last second out.
    @MainActor @Test func aFilmThatEndsBeforeThePageHearsOfItsSkipStaysEnded() async throws {
        let film = try await SkippedFilm(.wholeFilm)
        defer { film.close() }
        try #require(await film.waitForStart())
        film.app.isImmersiveSpaceOpen = true
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(5)) {
            film.app.activeVideoRenderer != nil && film.engine.isPlaying && film.engine.playbackState == .playing
        })
        let session = try #require(film.engine.picturePresentation.formatOwner), player = session.engine
        let target = film.engine.duration - 1, tellPage = session.onStateChanged
        var hasLanded = false, endedFirst = false
        session.onStateChanged = { state in
            tellPage?(state)
            guard !hasLanded, state == .playing, player.currentTime >= target - 0.05 else { return }
            hasLanded = true
            let limit = Date(timeIntervalSinceNow: 3)
            while player.state == .playing, Date() < limit { RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.02)) }
            endedFirst = player.state == .ended
        }
        film.skipInTheRoom(to: target)
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(10)) { hasLanded })
        try #require(endedFirst, "the order this test needs: \(player.state) at \(player.currentTime)")
        #expect(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(5)) { film.engine.hasPlaybackEnded },
                "\(player.state) at \(player.currentTime)")
        #expect(player.state == .ended && player.currentTime >= target)
        let steps = film.steps.withLock { $0 }
        #expect(steps.ends == [false] && steps.stops.isEmpty, "\(steps)")
        let saved = try #require(await film.watched(), "saved as watched, not at the film's beginning")
        #expect(saved.isCompleted && saved.progress >= target, "\(saved.progress)")
    }

    /// F32: Play from the system on an ended film is a press on Replay. The film starts from its beginning, as one that is
    /// played again, and a second press while the first still waits does not take it back.
    @MainActor @Test func playFromTheSystemAfterTheEndDoesReplay() async throws {
        let film = try await SkippedFilm(.wholeFilm)
        defer { film.close() }
        try #require(await film.waitForStart())
        let session = try #require(film.engine.picturePresentation.formatOwner)
        let controls = try #require(session.systemControls, "the page gives its session to the system")
        for _ in 0..<5 { try #require(film.host.activate("Forward 30 seconds")) }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(15)) {
            film.engine.hasPlaybackEnded && session.state == .ended
        }, "\(session.state) at \(film.engine.currentTime)")
        #expect(controls.perform(.play) == .success)
        #expect(controls.perform(.toggle) == .noActionableNowPlayingItem, "the first press still waits")
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(10)) {
            film.engine.isPlaying && !film.engine.hasPlaybackEnded && film.engine.currentTime > 0.5 && film.engine.currentTime < 20
        }, "\(session.state) at \(film.engine.currentTime)")
        let steps = film.steps.withLock { $0 }
        #expect(steps.ends.count == 1 && steps.stops.isEmpty && steps.openingsStarted == 1, "\(steps)")
        #expect(controls.perform(.toggle) == .success)
        #expect(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(5)) { !film.engine.isPlaying && !film.engine.isPlaybackRequested },
                "an ordinary pause again")
    }

    /// While the next episode counts down, the same press would throw it away. It is declined, and the countdown goes on.
    /// Once the viewer has said Not Now, it does Replay. The next episode is found after the end, so that the count starts
    /// from ten.
    @MainActor @Test func playFromTheSystemLeavesTheNextEpisodesCountdownAlone() async throws {
        let film = try await SkippedFilm(.episodeEndsJustAfterFourteen, holding: [.nextEpisode])
        defer { film.close() }
        try await film.app.database.setSetting(key: SettingsKeys.autoPlayNext, value: "true")
        try #require(await film.waitForStart())
        let session = try #require(film.engine.picturePresentation.formatOwner), controls = try #require(session.systemControls)
        film.app.isImmersiveSpaceOpen = true
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(5)) { film.app.activeVideoRenderer != nil })
        film.skipInTheRoom(to: 13.5)
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(20)) {
            film.engine.hasPlaybackEnded && session.state == .ended
        }, "\(session.state) at \(film.engine.currentTime)")
        film.app.isImmersiveSpaceOpen = false
        film.host.rootView.layoutIfNeeded()
        film.release(.nextEpisode)
        func says(_ words: String) -> Bool { film.host.accessibleText().contains { $0.localizedCaseInsensitiveContains(words) } }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(5)) { says("up next") }, "\(film.host.accessibleText())")
        try #require(!says(PlayerAutoplayNextPolicy.manualPromptMessage), "it counts down: \(film.host.accessibleText())")
        #expect(controls.perform(.play) == .noActionableNowPlayingItem)
        #expect(controls.perform(.toggle) == .noActionableNowPlayingItem)
        try await Task.sleep(for: .seconds(1))
        #expect(session.state == .ended && film.engine.hasPlaybackEnded)
        #expect(says("up next"), "still offered: \(film.host.accessibleText())")
        try #require(film.host.activate("Dismiss Up Next"), "\(film.host.accessibleText())")
        #expect(controls.perform(.play) == .success)
        #expect(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(10)) {
            film.engine.isPlaying && !film.engine.hasPlaybackEnded && film.engine.currentTime < 5
        }, "\(session.state) at \(film.engine.currentTime)")
    }

    /// The same press while Up Next stands without counting (Autoplay is off), while the next episode opens, and after
    /// that opening has failed. It is declined each time, and the offer stays. After Not Now it does Replay.
    @MainActor @Test func playFromTheSystemLeavesUpNextAlone() async throws {
        let film = try await SkippedFilm(.episodeEndsJustAfterFourteen, holding: [.nextEpisode, .position])
        defer { film.close() }
        try #require(await film.waitForStart())
        let session = try #require(film.engine.picturePresentation.formatOwner), controls = try #require(session.systemControls)
        try await film.endWithUpNext()
        #expect(controls.perform(.play) == .noActionableNowPlayingItem, "it stands")
        try #require(film.showsUpNext && film.engine.hasPlaybackEnded, "\(film.host.accessibleText())")

        film.keepTheNextEpisodeOpening()
        try #require(film.press("Play Next"), "\(film.host.accessibleText())")
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(2)) {
            film.button("Cancel loading next episode") != nil
        }, "\(film.host.accessibleText())")
        #expect(controls.perform(.play) == .noActionableNowPlayingItem, "it opens the next episode")
        #expect(film.button("Cancel loading next episode") != nil)

        func hasFailed() -> Bool { film.button("Retry") != nil || film.button("Next Episode Options") != nil }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(8)) { hasFailed() }, "\(film.host.accessibleText())")
        #expect(controls.perform(.toggle) == .noActionableNowPlayingItem, "the next episode did not open")
        try await Task.sleep(for: .milliseconds(500))
        #expect(hasFailed() && session.state == .ended && film.engine.hasPlaybackEnded, "\(film.host.accessibleText())")

        film.release(.position)
        try #require(film.press("Dismiss Up Next"), "\(film.host.accessibleText())")
        #expect(controls.perform(.play) == .success)
        #expect(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(10)) {
            film.engine.isPlaying && !film.engine.hasPlaybackEnded && film.engine.currentTime < 5
        }, "\(session.state) at \(film.engine.currentTime)")
    }

    /// Play on a phone goes by the same rule: Up Next stays, and after Not Now the film starts over.
    @MainActor @Test func playOnThePhoneLeavesUpNextAlone() async throws {
        let film = try await SkippedFilm(.episodeEndsJustAfterFourteen, holding: [.nextEpisode])
        defer { film.close() }
        try #require(await film.waitForStart())
        let remote = try #require(film.phoneRemote.host)
        let phone = YAWFPhoneRemoteTests.FakeServer()
        remote.start(transport: phone, hooks: .init(apply: { remote.enqueue($0) }, state: { remote.reportedState }))
        defer { remote.stop() }
        await phone.pair()
        /// True once the page has taken the command.
        func pressesPlay(_ number: Int) async -> Bool {
            await phone.enqueue([.init(sequence: number, command: .play)])
            for _ in 0..<200 {
                if await phone.afterValues.last == number, remote.inbox.isEmpty { return true }
                try? await Task.sleep(for: .milliseconds(25))
            }
            return false
        }
        try await film.endWithUpNext()
        try #require(await pressesPlay(1), "\(remote.phase)")
        try await Task.sleep(for: .milliseconds(500))
        #expect(film.showsUpNext && film.engine.hasPlaybackEnded, "at \(film.engine.currentTime): \(film.host.accessibleText())")
        if film.showsUpNext { #expect(film.press("Dismiss Up Next")) }
        try #require(await pressesPlay(2), "\(remote.phase)")
        #expect(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(10)) {
            film.engine.isPlaying && !film.engine.hasPlaybackEnded && film.engine.currentTime < 5
        }, "at \(film.engine.currentTime)")
    }

    /// Back ten seconds shortly before the end. The film goes on from there to
    /// its end, and until then nothing calls it finished; then it is, at the
    /// end and not at the place the skip asked for. The new picture is noticed
    /// in one case and not in the other.
    @MainActor @Test(arguments: [true, false])
    fileprivate func aSkipBackNearTheEndPlaysOnToTheEnd(overlooked: Bool) async throws {
        let film = try await SkippedFilm(.fastFilm)
        defer { film.close() }
        try #require(await film.waitForStart())
        let session = try #require(film.engine.picturePresentation.formatOwner)
        for _ in 0..<13 { try #require(film.host.activate("Forward 10 seconds")) }
        let late = film.engine.currentTime
        try #require(late > 130 && late < 145, "\(late)")
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(10)) {
            film.engine.isPlaying && session.enginePosition >= late && film.engine.currentTime > late
        })
        session.overlooksSeekPictures = overlooked
        try #require(film.host.activate("Back 10 seconds"))
        try #require(film.engine.currentTime < film.engine.duration - 10)
        var finishedOnTheWay = false
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(30)) {
            if film.engine.hasPlaybackEnded, session.enginePosition < film.engine.duration - 0.5 { finishedOnTheWay = true }
            return film.engine.hasPlaybackEnded || film.engine.playbackState == .failed
        })
        let steps = film.steps.withLock { $0 }
        #expect(!finishedOnTheWay && steps.ends.count == 1 && steps.stops.isEmpty, "\(steps)")
        let saved = try #require(await film.watched())
        #expect(saved.isCompleted && saved.progress >= film.engine.duration * 0.9, "\(saved.progress)")
        #expect(film.engine.currentTime >= film.engine.duration - 0.5)
    }

    /// The accepted case: a copy of which only the first four seconds are there,
    /// skipped to within half a minute of its stated end. It counts as finished,
    /// and the clock stays where the viewer went, though nothing was there to
    /// play: read four times a second, it must not fall back.
    @MainActor @Test func aSkipIntoTheMissingLastHalfMinuteKeepsItsPlace() async throws {
        let film = try await SkippedFilm(.cutFilm)
        defer { film.close() }
        try #require(await film.waitForStart())
        for _ in 0..<4 { try #require(film.host.activate("Forward 30 seconds")) }
        let place = film.engine.currentTime
        try #require(place >= 120 && place < 125, "\(place)")
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(15)) {
            film.engine.hasPlaybackEnded || film.engine.playbackState == .failed
        })
        try await Task.sleep(for: .milliseconds(600))
        let steps = film.steps.withLock { $0 }
        #expect(steps.ends.count == 1 && steps.stops.isEmpty, "\(steps)")
        #expect(abs(film.engine.currentTime - place) < 1, "\(film.engine.currentTime)")
    }

    /// Two episodes of 75 seconds in a file that breaks off after four. The
    /// first one is not finished then, whether the viewer skipped past the
    /// break or just watched: the failure screen, no Up Next and no mark.
    @MainActor @Test(arguments: [true, false])
    fileprivate func anEpisodeThatBreaksOffIsNotFinished(skips: Bool) async throws {
        let film = try await SkippedFilm(.cutEpisode)
        defer { film.close() }
        try #require(await film.waitForStart())
        let session = try #require(film.engine.picturePresentation.formatOwner)
        try #require(session.activeAuthoredSection == 0..<75)
        if skips { try #require(film.host.activate("Forward 30 seconds")) }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(30)) {
            film.engine.playbackState == .failed || film.engine.hasPlaybackEnded
        })
        let steps = film.steps.withLock { $0 }
        #expect(steps.ends.isEmpty && steps.stops == [.showFailure], "\(steps)")
        #expect(film.engine.playbackState == .failed && !film.engine.hasPlaybackEnded)
        #expect(session.completedSectionEnd == nil && film.engine.completedEpisodeBoundary == nil)
        // The clock is still read four times a second: it must not say 75 now.
        try await Task.sleep(for: .milliseconds(600))
        #expect(film.engine.currentTime < 40, "\(film.engine.currentTime)")
        #expect(try await film.saved()?.isCompleted != true)
    }

    /// F13: a skip into the last quarter second of an episode in a combined
    /// file. The episode ends before the skip is confirmed, and it still counts
    /// as finished: Up Next and Repeat start from that.
    @MainActor @Test func aSkipIntoTheLastMomentOfAnEpisodeFinishesIt() async throws {
        let film = try await SkippedFilm(.episode)
        defer { film.close() }
        try #require(await film.waitForStart())
        let session = try #require(film.engine.picturePresentation.formatOwner)
        try #require(session.activeAuthoredSection == 0..<6.125)
        session.overlooksSeekPictures = true
        try #require(film.host.activate("Forward 10 seconds"))
        try #require(film.engine.currentTime == 5.875)
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(10)) { session.completedSectionEnd == 6.125 })
        #expect(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(2)) { film.engine.hasPlaybackEnded })
        #expect(film.engine.completedEpisodeBoundary == 6.125)
        #expect(film.engine.playbackState != .failed)
        let steps = film.steps.withLock { $0 }
        #expect(steps.ends == [true] && steps.stops.isEmpty, "\(steps)")
        let saved = try #require(await film.watched())
        #expect(saved.isCompleted && saved.progress > 6 && saved.progress < 6.125, "\(saved.progress)")
    }

    /// The control: a copy that breaks off is still a failure when the skip
    /// asked for a place far from the end.
    @Test func aSkipFarFromTheEndDoesNotExcuseACopyThatBreaksOff() throws {
        let owner = identity()
        var checkpoint = PlayerSeekCheckpoint()
        func place(from seen: TimeInterval = 1, to target: TimeInterval, stoppedAt: TimeInterval) throws -> TimeInterval {
            let request = checkpoint.begin(owner: owner, from: seen, to: target)
            try #require(request?.target == target)
            return checkpoint.placeAtEnd(stoppedAt: stoppedAt, lastSeen: seen, for: owner)
        }
        func isEarly(_ place: TimeInterval, of duration: TimeInterval = 150) -> Bool {
            PlayerViewStatePolicy.isPrematureKSPlayerFinish(lastObservedPlaybackTime: place, duration: duration)
        }
        // Nothing was there to play.
        #expect(try isEarly(place(to: 31, stoppedAt: 0)) && isEarly(place(to: 119, stoppedAt: 0)))
        #expect(try !isEarly(place(to: 120, stoppedAt: 0)) && !isEarly(place(to: 150, stoppedAt: 0)))
        // Played on past the skip's place without its confirmation.
        #expect(try place(to: 60, stoppedAt: 150) == 150)
        // Back from the last half minute: the place before the skip is no
        // excuse for a copy that breaks off, and no loss when it plays on.
        #expect(try place(from: 145, to: 100, stoppedAt: 0) == 100)
        #expect(try isEarly(place(from: 145, to: 100, stoppedAt: 104)))
        #expect(try place(from: 145, to: 100, stoppedAt: 150) == 150)
        // An episode is measured against its own end.
        #expect(try isEarly(place(to: 31, stoppedAt: 0), of: 75) && !isEarly(place(to: 60, stoppedAt: 0), of: 75))
        // Too old to be the skip that ran into this end.
        let later = ProcessInfo.processInfo.systemUptime + PlayerSeekCheckpoint.unreachedTargetLifetime + 1
        #expect(checkpoint.placeAtEnd(stoppedAt: 4, lastSeen: 1, for: owner, now: later) == 4)
        // No skip: the last position seen, or the engine's if no tick followed.
        checkpoint.reset()
        #expect(checkpoint.placeAtEnd(stoppedAt: 0, lastSeen: 149, for: owner) == 149)
        #expect(checkpoint.placeAtEnd(stoppedAt: 150, lastSeen: 1, for: owner) == 150)
        #expect(checkpoint.placeAtEnd(stoppedAt: .nan, lastSeen: 1, for: owner) == 1)
    }

    /// A silent film in the mounted player that stops where the test needs it
    /// to, with its opening, room and reconnect held for as long as it asks.
    @MainActor fileprivate final class SkippedFilm {
        /// `file` is the reopened film's first read, before its session knows
        /// the file. `nextEpisode` is the answer of the look-up of the next one.
        /// `version` is Apple's player getting another version ready. `clearing`
        /// is an opening that has begun, before it clears what the film before
        /// it had played: every opening passes it, so a test asks for it late.
        /// `position` is the next episode's saved position, see `keepTheNextEpisodeOpening`.
        enum Hold: Sendable { case opening, reopening, room, reconnect, file, nextEpisode, version, clearing, position }
        /// How the film stops, and whether VPStudio Player plays it as the
        /// fallback of a saved choice of Apple's player.
        struct Copy: Sendable, CustomTestStringConvertible {
            /// 16 seconds whose source loses exactly the read a skip asks for.
            static let losesASkip = Self(stop: nil, isFallback: false)
            /// 150 seconds of which the first four arrive. From a server that is
            /// a lost connection (a failed read); in a downloaded file the film
            /// just ends, with no error. They play at a quarter of the speed:
            /// the four seconds last sixteen, so a slow first layout does not
            /// miss them. A longer film would pass the five seconds from which
            /// a failure reconnects instead of showing the failure screen.
            static let stopping: [Self] = [PlayerMidPlaybackRecovery.Stop.failed, .endedEarly].flatMap { stop in
                [false, true].map { Self(stop: stop, isFallback: $0) }
            }
            /// The first one at a quarter of the speed: time to lock the controls.
            static let slowlyLosesASkip = Self(stop: nil, isFallback: false, speed: 0.25)
            /// The first one again, without its pictures after 14.17 seconds.
            /// A quarter of the speed gives its opening time to finish first.
            static let endsJustAfterFourteen = Self(stop: nil, isFallback: false, speed: 0.25, endsAfterFourteen: true)
            /// The same as an episode whose next one is saved on the device.
            static let episodeEndsJustAfterFourteen = Self(stop: nil, isFallback: false, speed: 0.25, endsAfterFourteen: true, hasNextEpisode: true)
            /// Six silent seconds in Apple's player.
            static let applesFilm = Self(stop: nil, isFallback: true, whole: .apples)
            /// 150 seconds that VPStudio Player plays, and the six seconds for
            /// Apple's player as another version.
            static let twoVersions = Self(stop: nil, isFallback: true, whole: .sideBySide)
            /// 150 seconds, all of them there.
            static let wholeFilm = Self(stop: nil, isFallback: false, whole: .film, skip: 30)
            /// The same at three times the speed.
            static let fastFilm = Self(stop: nil, isFallback: false, whole: .film, speed: 3)
            /// The first episode, 0 to 6.125, of a file that holds two.
            static let episode = Self(stop: nil, isFallback: false, whole: .episode)
            /// 150 seconds of which the first four are there.
            static let cutFilm = Self(stop: .endedEarly, isFallback: false, skip: 30)
            /// Two episodes of 75 seconds, of which the first four seconds arrive.
            static let cutEpisode = Self(stop: .endedEarly, isFallback: false, whole: .episode, skip: 30)
            enum Whole: Sendable { case film, episode, apples, sideBySide }
            let stop: PlayerMidPlaybackRecovery.Stop?
            let isFallback: Bool
            var whole: Whole?
            var skip = 10
            var speed: Double?
            var endsAfterFourteen = false
            var hasNextEpisode = false
            var testDescription: String { "\(stop.map { "\($0)" } ?? "loses a skip")\(isFallback ? ", fallback" : "")" }
        }
        struct Reads: Sendable {
            var nextID = 0
            var armedThrough = 0
            var targetRange: Range<Int64>?
            var refusesTarget = false
            var lastEnd: [Int: Int64] = [:]
            var dropped: [Range<Int64>] = []
            var recovered = false
        }
        struct Steps: Sendable {
            var openingsStarted = 0, openings = 0, openingsEnded = 0, reconnects = 0, fileReads = 0, versions = 0, clearings = 0
            var roomRequests = 0, roomOpenings = 0
            var stops: [PlayerMidPlaybackRecovery.Response] = []
            var ends: [Bool] = []
            var held: Set<Hold>
        }
        final class Shared<Value: Sendable>: Sendable {
            private let value: Mutex<Value>
            init(_ initial: Value) { value = Mutex(initial) }
            func withLock<R: Sendable>(_ body: (inout Value) -> R) -> R { value.withLock { body(&$0) } }
        }

        let reads = Shared(Reads())
        let steps: Shared<Steps>
        /// A digest of each picture prepared for a room's screen.
        let roomPictures = Shared([Int]())
        /// Runs in the call that shows a reconnect's first new picture.
        @MainActor final class NewPicture { var act: (() -> Void)? }
        let newPicture = NewPicture()
        /// The page's phone remote, which a test starts as the page's own button does.
        @MainActor final class PhoneRemote { var host: PhoneRemoteHost? }
        let phoneRemote = PhoneRemote()
        let app: AppState
        let engine = VPPlayerEngine()
        let request: PlayerSessionRequest
        let host: SwiftUIViewDiagnosticHost.LiveHost
        private let holds: Set<Hold>
        private let skip: Int
        private let server: NativeMediaMultiFixtureServer?
        private let folder: URL?
        private let nextFolder: URL?
        private let otherFolder: URL?
        /// The other version's name in the list.
        let otherVersion: String?
        private let clusters: [Int64]
        private let chunk = 16_384
        private let domain = "reconnect-\(UUID())"
        private final class Closing { var value = false, count = 0 }
        private let closing = Closing()

        init(_ copy: Copy = .losesASkip, holding holds: Set<Hold> = [], asksToResumeAt saved: TimeInterval? = nil) async throws {
            self.holds = holds
            skip = copy.skip
            let steps = Shared(Steps(held: holds))
            self.steps = steps
            let stream: StreamInfo
            (stream, clusters, server, folder) = if let stop = copy.stop {
                try Self.cutShort(stop, isFallback: copy.isFallback, holdsTwoEpisodes: copy.whole == .episode)
            } else if let whole = copy.whole {
                try Self.complete(whole)
            } else {
                try Self.losingASkip(reads: reads, steps: steps, chunk: chunk, endsAfterFourteen: copy.endsAfterFourteen)
            }
            let other = copy.whole == .sideBySide ? try Self.complete(.apples) : nil
            otherFolder = other?.folder
            otherVersion = other.map { PlayerSourceChoicePolicy.displayName(for: $0.0) }
            let versions = [stream] + (other.map { [$0.0] } ?? [])
            let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
            try await database.migrate()
            try await database.setSetting(key: SettingsKeys.subtitleAutoSearch, value: "false")
            try await database.setSetting(key: SettingsKeys.playerPlaybackMode,
                value: (copy.isFallback ? PlayerPlaybackMode.apple : .ksPlayerDirect).rawValue)
            if let speed = copy.speed ?? (copy.stop == nil ? nil : 0.25) {
                try await database.setSetting(key: SettingsKeys.defaultPlaybackSpeed, value: "\(speed)")
            }
            if holds.contains(.room) { _ = try await database.saveEnvironmentPlaybackStart(.cinema) }
            @Sendable func wait(at hold: Hold) async { await Self.wait(at: hold, in: steps) }
            let savedNext = copy.hasNextEpisode ? try await Self.savingTheNextEpisode(in: database) : nil
            nextFolder = savedNext?.folder
            app = IsolatedAppState.make(database: database, downloadManager: savedNext?.downloads, testHooks: .init(
                beforePlayerReportsReady: {
                    // `reopening` is the same wait in the second opening.
                    let opening = steps.withLock { $0.openings += 1; return $0.openings }
                    if opening <= 2 { await wait(at: opening == 1 ? .opening : .reopening) }
                },
                beforePlayerClearsTheOldFilm: {
                    steps.withLock { $0.clearings += 1 }
                    await wait(at: .clearing)
                },
                beforePlayerReconnects: {
                    steps.withLock { $0.reconnects += 1 }
                    await wait(at: .reconnect)
                },
                beforeNextEpisodeAnswer: { await wait(at: .nextEpisode) },
                playerRoomStep: { step in
                    switch step {
                    case .asked:
                        steps.withLock { $0.roomRequests += 1 }
                        await wait(at: .room)
                        return true
                    case .opening:
                        // Counted and refused: no room opens in a test.
                        steps.withLock { $0.roomOpenings += 1 }
                        return false
                    }
                },
                playerEvent: { [newPicture] event in
                    if event == .reconnectShowsPicture { MainActor.assumeIsolated { newPicture.act?() } }
                    steps.withLock {
                        switch event {
                        case .openingStarted: $0.openingsStarted += 1
                        case .openingEnded: $0.openingsEnded += 1
                        case .filmStopped(let response): $0.stops.append(response)
                        case .filmEnded(let unconfirmed): $0.ends.append(unconfirmed)
                        case .reconnectShowsPicture: break
                        }
                    }
                },
                playerPhoneRemote: { [phoneRemote] in phoneRemote.host = $0 },
                roomPictures: { [roomPictures] picture in
                    guard let digest = Self.digest(of: picture) else { return }
                    roomPictures.withLock { $0.append(digest) }
                }))
            var request = PlayerSessionRequest(stream: stream, availableStreams: versions,
                mediaTitle: "Harbor", mediaId: "film", episodeId: copy.whole == .episode || copy.hasNextEpisode ? "s2e1" : nil)
            if copy.hasNextEpisode { request.pendingNextEpisodeLookup = EpisodePlaybackCoordinate(season: 2, episode: 1) }
            if server == nil {
                request.playbackScope = .downloadsOnly
                request.initialDownloadedStart = saved.map { .offerResume(time: $0, duration: 150) } ?? .beginning
            }
            self.request = request
            app.activePlayerSession = request
            let defaults = try #require(UserDefaults(suiteName: domain))
            var controls = PlayerControlPreferences.standard
            controls.hideAfterSeconds = 0
            controls.seekInterval = copy.skip
            if other != nil {
                controls.dockShortcut = .versions
                controls.toggleDockShortcut(.jump)
                controls.toggleDockShortcut(.window)
            }
            defaults.set(controls.encoded, forKey: PlayerControlPreferences.storageKey)
            let closing = closing
            let requestID = request.id
            @MainActor func getReady(_ version: StreamInfo) async throws -> PreparedPlaybackSession {
                steps.withLock { $0.versions += 1 }
                await wait(at: .version)
                return try await AVPlayerEngine().prepare(stream: version)
            }
            let player = PlayerView(stream: stream, availableStreams: versions, mediaTitle: request.mediaTitle,
                mediaId: request.mediaId, episodeId: request.episodeId, sessionID: request.id, sessionRequest: request,
                prepareAVPlayerSessionOverride: holds.contains(.version) ? getReady : nil)
                .environment(app).environment(engine).environment(CinemaSettings(loadPersisted: false, defaults: defaults))
                .defaultAppStorage(defaults).environment(\.artworkDemandSuspended, true)
                // The browser's window offers its shape only when it can be resized. Not a scene, so nothing is resized.
                .environment(\.resizablePlaybackHost, other == nil ? nil : ObjectIdentifier(app))
                .environment(\.closeBrowserHostedPlayback, { owner in
                    closing.count += 1
                    if !closing.value || owner != requestID { Issue.record("Unexpected player close") }
                }).frame(width: 1100, height: 680)
            host = SwiftUIViewDiagnosticHost.LiveHost(player, width: 1100, height: 680)
        }

        typealias Source = (StreamInfo, clusters: [Int64], server: NativeMediaMultiFixtureServer?, folder: URL?)

        /// No hold ends when its task is cancelled: what follows a cancelled
        /// hold is what the test looks at.
        private static func wait(at hold: Hold, in steps: Shared<Steps>) async {
            while steps.withLock({ $0.held.contains(hold) }) {
                await Task { try? await Task.sleep(for: .milliseconds(20)) }.value
            }
        }

        /// The film with its last Cluster (14 to 16 seconds) empty after its
        /// first four pictures. The file keeps its length, its index and
        /// everything's place. One cut off there has no index, and its last ten
        /// kilobytes fit in the reader's buffer: a skip there read nothing that
        /// could be lost.
        private static func withoutPicturesAfterFourteen(_ film: Data) throws -> Data {
            var data = film
            func size(at place: Int) -> (bytes: Int, value: Int) {
                let bytes = data[place].leadingZeroBitCount + 1
                let first = Int(data[place]) & (1 << (8 - bytes) - 1)
                return (bytes, data[(place + 1)..<(place + bytes)].reduce(first) { $0 << 8 | Int($1) })
            }
            let cluster = 575_658
            try #require(data[cluster...].starts(with: [0x1F, 0x43, 0xB6, 0x75]))
            let whole = size(at: cluster + 4)
            var place = cluster + 4 + whole.bytes, pictures = 0
            let end = place + whole.value
            while place < end {
                let element = size(at: place + 1)
                if data[place] == 0xA3 {
                    pictures += 1
                    // From a picture to an element that players skip.
                    if pictures > 4 { data[place] = 0xEC }
                }
                place += 1 + element.bytes + element.value
            }
            try #require(place == end && pictures == 48)
            return data
        }

        private static func losingASkip(reads: Shared<Reads>, steps: Shared<Steps>, chunk: Int, endsAfterFourteen: Bool) throws -> Source {
            let whole = try Data(contentsOf: try NativeEngineFixtures.url("NativeMediaAuthoredChapters.mkv"))
            let data = endsAfterFourteen ? try withoutPicturesAfterFourteen(whole) : whole
            // This file has one closed GOP per two-second Matroska Cluster.
            // Derive byte starts from its contents, not from a playback timer.
            let signature = Data([0x1F, 0x43, 0xB6, 0x75])
            var clusters: [Int64] = []
            var remaining = data.startIndex..<data.endIndex
            while let cluster = data.range(of: signature, in: remaining) {
                clusters.append(Int64(cluster.lowerBound))
                remaining = cluster.upperBound..<data.endIndex
            }
            try #require(clusters.count == 8)
            let input = try SourceRangeInput(length: Int64(data.count), chunkBytes: chunk,
                                            subtitles: [], checkMode: {}, makeFetch: {
                let id = reads.withLock { state in state.nextID += 1; return state.nextID }
                return { bytes in
                    let shouldDrop = reads.withLock { state in
                        let previous = state.lastEnd.updateValue(bytes.upperBound, forKey: id)
                        if id > state.armedThrough, state.targetRange == nil || state.refusesTarget,
                           !state.dropped.isEmpty, bytes.lowerBound == 0 {
                            state.recovered = true
                        }
                        guard let target = state.targetRange else { return false }
                        if state.refusesTarget, id > state.armedThrough, bytes.overlaps(target) {
                            state.dropped.append(bytes)
                            return true
                        }
                        // Lose exactly the indexed request from the old cursor,
                        // not an in-flight sequential read, probe or replacement.
                        guard let previous, previous != bytes.lowerBound,
                              id <= state.armedThrough, bytes == target else { return false }
                        state.dropped.append(bytes)
                        if !state.refusesTarget { state.targetRange = nil }
                        return true
                    }
                    if shouldDrop { throw SourceIssue.unavailable }
                    if reads.withLock({ !$0.dropped.isEmpty && id > $0.armedThrough }) {
                        steps.withLock { $0.fileReads += 1 }
                        await wait(at: .file, in: steps)
                    }
                    return data.subdata(in: Int(bytes.lowerBound)..<Int(bytes.upperBound))
                }
            })
            return (try input.stream(for: .init(id: "Film.mkv", name: "Film.mkv",
                                                      isFolder: false, size: Int64(data.count))), clusters, nil, nil)
        }

        /// The same file with the chapters of two episodes, 75 seconds each, in
        /// the place of its tags, which nothing here reads.
        private static func givingTwoEpisodes(to data: Data) throws -> Data {
            func element(_ id: [UInt8], _ body: [UInt8]) -> [UInt8] { id + [0x80 | UInt8(body.count)] + body }
            func time(_ id: UInt8, _ seconds: UInt64) -> [UInt8] {
                let nanoseconds = seconds * 1_000_000_000
                return element([id], (0..<8).reversed().map { UInt8(truncatingIfNeeded: nanoseconds >> (8 * UInt64($0))) })
            }
            func chapter(_ number: UInt8, _ title: String, from start: UInt64, to end: UInt64) -> [UInt8] {
                let name: [UInt8] = element([0x85], Array(title.utf8)) + element([0x43, 0x7C], Array("und".utf8))
                let times: [UInt8] = time(0x91, start) + time(0x92, end)
                return element([0xB6], element([0x73, 0xC4], [number]) + times + element([0x80], name))
            }
            let both: [UInt8] = chapter(1, "Episode 1", from: 0, to: 75) + chapter(2, "S02E04", from: 75, to: 150)
            let chapters = element([0x10, 0x43, 0xA7, 0x70], element([0x45, 0xB9], both))
            let tags = 450..<585
            try #require(data[tags].starts(with: [0x12, 0x54, 0xC3, 0x67]) && data[tags.upperBound...].starts(with: [0x1F, 0x43, 0xB6, 0x75]))
            // The rest is an element that players skip.
            let filler = element([0xEC], [UInt8](repeating: 0, count: tags.count - chapters.count - 2))
            var file = data
            file.replaceSubrange(tags, with: chapters + filler)
            try #require(file.count == data.count)
            return file
        }

        private static func cutShort(_ stop: PlayerMidPlaybackRecovery.Stop, isFallback: Bool,
                                     holdsTwoEpisodes: Bool) throws -> Source {
            // The first two Clusters: 3.9 seconds of the 150 the file declares.
            var data = try Data(contentsOf: try NativeEngineFixtures.url("NativeRemoteDropVideoOnly.mkv")).prefix(514_977)
            if holdsTwoEpisodes { data = try givingTwoEpisodes(to: data) }
            // Side by side is VPStudio Player's even when Apple's player is
            // saved: the route a fallback from Apple's player takes.
            let name = holdsTwoEpisodes ? "Harbor.S02E01E04.H264.mkv"
                : isFallback ? "Harbor.2010.3D.SBS.1080p.x264.mkv" : "Harbor.2010.1080p.x264.mkv"
            if stop == .failed {
                let server = try NativeMediaMultiFixtureServer(resources: ["/dld/movie": Data(data)])
                let link = try server.start().appendingPathComponent("dld/movie")
                let stream = Fixtures.stream(url: link.absoluteString, fileName: name).markingTrustedConfiguredServerURL()
                if isFallback { try requireFallbackRoute(stream) }
                return (stream, [], server, nil)
            }
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("cut-short-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let file = folder.appendingPathComponent(name)
            try data.write(to: file)
            let stream = StreamInfo.nativeLocal(file)
            if isFallback { try requireFallbackRoute(stream) }
            return (stream, [], nil, folder)
        }

        private static func complete(_ whole: Copy.Whole) throws -> Source {
            let (fixture, name) = switch whole {
            case .film: ("NativeRemoteDropVideoOnly.mkv", "Harbor.2010.1080p.x264.mkv")
            case .sideBySide: ("NativeRemoteDropVideoOnly.mkv", "Harbor.2010.3D.SBS.1080p.x264.mkv")
            case .episode: ("NativeMediaCombinedEpisodeChapters.mkv", "Harbor.S02E01E04.H264.mkv")
            case .apples: ("NativeLocalEmbeddedCaption.mp4", "Harbor.2010.1080p.x264.mp4")
            }
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("whole-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let file = folder.appendingPathComponent(name)
            try FileManager.default.copyItem(at: try NativeEngineFixtures.url(fixture), to: file)
            let stream = StreamInfo.nativeLocal(file)
            if whole == .sideBySide { try requireFallbackRoute(stream) }
            return (stream, [], nil, folder)
        }

        private static func requireFallbackRoute(_ stream: StreamInfo) throws {
            let order = PlayerEngineSelector().engineOrder(for: stream, playbackMode: .apple)
            try #require(PlayerPlaybackEngineRoute(streamID: stream.id, playbackMode: .apple, orderedEngines: order)
                .isCompatibilityRecovery(for: stream.id))
        }

        /// A skip in the first quarter second has no confirmed position to
        /// leave from, so the player records no target and cannot reconnect
        /// there. That is the product's rule, not what these tests ask, so they
        /// wait until the film counts as started.
        func waitForStart() async -> Bool {
            await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(10)) {
                engine.isPlaying && engine.currentTime >= PlayerViewStatePolicy.postStartProgressMinimumTime
                    && engine.duration > 10
                    && steps.withLock { [holds] in
                        holds.contains(.opening) ? $0.openings == 1
                            : holds.contains(.room) ? $0.roomRequests == 1 : $0.openingsEnded == 1
                    }
                    && host.accessibleText().contains("Forward \(skip) seconds")
            }
        }

        /// Until the opening stands at `hold`, whatever the film does meanwhile.
        func waitForHold(_ hold: Hold) async -> Bool {
            await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(10)) {
                steps.withLock { hold == .room ? $0.roomRequests == 1 : $0.openings == 1 }
            }
        }

        /// By its whole name: "Player Tools" begins with "Play" too.
        func button(_ name: String) -> NSObject? {
            SwiftUIViewDiagnosticHost.elements(host.rootView).first {
                $0.accessibilityLabel == name && $0.accessibilityTraits.contains(.button)
            }
        }
        func press(_ name: String) -> Bool { button(name)?.accessibilityActivate() == true }
        var playButton: NSObject? { button("Play") }
        func pressPlay() -> Bool { press("Play") }

        /// Why Subtitles waits; empty when it takes a press, nil when it is not there. The window can
        /// hold two copies of it: one that takes a press is enough.
        var subtitlesWaits: String? {
            let found = SwiftUIViewDiagnosticHost.elements(host.rootView).filter {
                $0.accessibilityLabel == "Subtitles" && $0.accessibilityTraits.contains(.button)
            }
            if found.contains(where: { !$0.accessibilityTraits.contains(.notEnabled) }) { return "" }
            return found.first.map { $0.accessibilityValue ?? "no reason" }
        }

        /// What a waiting control says, by any of its names; empty when it takes a press, nil when it is not there.
        func wait(of names: [String]) -> String? {
            let found = SwiftUIViewDiagnosticHost.elements(host.rootView).filter {
                names.contains($0.accessibilityLabel ?? "") && $0.accessibilityTraits.contains(.button)
            }
            if found.contains(where: { !$0.accessibilityTraits.contains(.notEnabled) }) { return "" }
            return found.first.map { $0.accessibilityValue ?? "no reason" }
        }

        /// The room's timeline: it asks for a time, not for a step.
        func skipInTheRoom(to time: TimeInterval) {
            NotificationCenter.default.post(name: .immersiveControlSeekToTime,
                object: ImmersiveTimelineSeek(sourceRevision: engine.immersiveTimelineRevision, time: time))
        }

        /// Season 2, episode 2 as a finished download, which nothing here opens:
        /// it is offered, and does not start by itself.
        private static func savingTheNextEpisode(in database: DatabaseManager) async throws -> (downloads: DownloadManager, folder: URL) {
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("next-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let file = folder.appendingPathComponent("next.mp4")
            try Data(repeating: 2, count: 8).write(to: file)
            try await database.saveDownloadTask(DownloadTask(id: "next", mediaId: "film", episodeId: "s2e2",
                fileName: file.lastPathComponent, status: .completed, bytesWritten: 8, totalBytes: 8,
                destinationPath: file.path, mediaTitle: "Harbor", mediaType: "series", seasonNumber: 2, episodeNumber: 2))
            try await database.setSetting(key: SettingsKeys.autoPlayNext, value: "false")
            return (DownloadManager(database: database, downloadsDirectory: folder, resumePersistedDownloadsOnInit: false), folder)
        }

        /// To the end, and the next episode is found only after it: Up Next stands on the page. Autoplay is off in
        /// these films, so it does not count.
        func endWithUpNext() async throws {
            app.isImmersiveSpaceOpen = true
            try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(5)) { app.activeVideoRenderer != nil })
            skipInTheRoom(to: 13.5)
            try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(20)) { engine.hasPlaybackEnded },
                         "at \(engine.currentTime)")
            app.isImmersiveSpaceOpen = false
            host.rootView.layoutIfNeeded()
            release(.nextEpisode)
            try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(5)) { showsUpNext }, "\(host.accessibleText())")
        }
        var showsUpNext: Bool { button("Dismiss Up Next") != nil }

        /// A save of the next episode's position that does not end. Its opening waits three seconds for it and then
        /// gives up: "Couldn't read the saved position."
        func keepTheNextEpisodeOpening() {
            _ = app.playbackCheckpointQueue.enqueue(checkpoint: .init(mediaID: "film", episodeID: "s2e2")) { [steps] in
                await Self.wait(at: .position, in: steps)
            }
        }

        func dropNextRead(at target: TimeInterval, andEveryLaterOne: Bool = false) -> Range<Int64> {
            let start = clusters[Int(max(0, target) / 2)]
            let expected = start..<(start + Int64(chunk))
            reads.withLock {
                $0.armedThrough = $0.nextID
                $0.targetRange = expected
                $0.refusesTarget = andEveryLaterOne
                $0.recovered = false
            }
            return expected
        }

        /// The mounted picture surfaces, the uppermost last.
        var surfaces: [NativeEngineVideoView] {
            func collect(_ view: UIView) -> [NativeEngineVideoView] {
                (view as? NativeEngineVideoView).map { [$0] } ?? view.subviews.flatMap(collect)
            }
            return collect(host.rootView)
        }

        /// The last picture a surface was given: a digest, nil if it never had one.
        /// It does not say whether the picture is still drawn, see `drawn`.
        func picture(on surface: NativeEngineVideoView) -> Int? {
            let display = surface.layer.sublayers?.compactMap { $0 as? AVSampleBufferDisplayLayer }.first
            return display?.sampleBufferRenderer.displayedPixelBuffer().flatMap { Self.digest(of: $0) }
        }

        nonisolated private static func digest(of buffer: CVPixelBuffer) -> Int? {
            guard CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else { return nil }
            defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
            guard let luma = CVPixelBufferGetBaseAddressOfPlane(buffer, 0) else { return nil }
            let width = CVPixelBufferGetWidthOfPlane(buffer, 0), row = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
            var digest = Hasher()
            for line in 0..<CVPixelBufferGetHeightOfPlane(buffer, 0) {
                digest.combine(bytes: UnsafeRawBufferPointer(start: luma + line * row, count: width))
            }
            return digest.finalize()
        }

        struct Colour: CustomStringConvertible {
            let red: UInt8, green: UInt8, blue: UInt8
            var isGreen: Bool { green > 200 && red < 60 && blue < 60 }
            var description: String { "\(red) \(green) \(blue)" }
        }

        /// The middle of a layer, drawn over green. Twenty frames, as a display
        /// draws them, and the last one counts: in the simulator the first is
        /// drawn before a layer that has just moved here hands over its picture.
        static func drawn(_ layer: CALayer) async throws -> Colour {
            let side = 64, all = CGRect(x: 0, y: 0, width: side, height: side)
            let behind = CALayer()
            behind.frame = all
            behind.backgroundColor = CGColor(red: 0, green: 1, blue: 0, alpha: 1)
            layer.frame = all
            behind.addSublayer(layer)
            defer { layer.removeFromSuperlayer() }
            let description = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: side, height: side, mipmapped: false)
            description.usage = [.renderTarget, .shaderRead]
            description.storageMode = .shared
            let texture = try #require(MTLCreateSystemDefaultDevice()?.makeTexture(descriptor: description))
            let renderer = CARenderer(mtlTexture: texture, options: nil)
            renderer.layer = behind
            renderer.bounds = all
            CATransaction.flush()
            for _ in 0..<20 {
                renderer.beginFrame(atTime: CACurrentMediaTime(), timeStamp: nil)
                renderer.addUpdate(all)
                renderer.render()
                renderer.endFrame()
                try await Task.sleep(for: .milliseconds(16))
            }
            try await Task.sleep(for: .milliseconds(100))
            var pixel = [UInt8](repeating: 0, count: 4)
            texture.getBytes(&pixel, bytesPerRow: 4 * side, from: MTLRegionMake2D(side / 2, side / 2, 1, 1), mipmapLevel: 0)
            try #require(pixel[3] > 0, "nothing was drawn at all")
            return Colour(red: pixel[2], green: pixel[1], blue: pixel[0])
        }

        /// The picture that was on screen when the film was closed. The skip
        /// waits for a read that fails, so no other picture follows it.
        func lastPictureBeforeTheReconnect() async throws -> Int {
            var last: Int?
            try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(10)) {
                if steps.withLock({ $0.reconnects }) == 1 { return true }
                last = surfaces.last.flatMap { picture(on: $0) } ?? last
                return false
            })
            return try #require(last)
        }

        /// The skip buttons are off and say why, and pressing one, or a key,
        /// moves nothing.
        func expectSkipsAreRefused(sourceLocation: SourceLocation = #_sourceLocation) {
            let place = engine.currentTime
            let forward = engine.relativeSeekDecision(in: engine.immersiveEpisodeTimeline, offset: TimeInterval(skip), state: engine.playbackState)
            #expect(forward == .reconnecting && forward.unavailableReason == "Reconnecting", sourceLocation: sourceLocation)
            for button in ["Forward", "Back"] { host.activate("\(button) \(skip) seconds") }
            host.rootView.layoutIfNeeded()
            #expect(engine.currentTime == place, "\(engine.currentTime), not \(place)", sourceLocation: sourceLocation)
        }

        var showsUnlock: Bool { host.accessibleText().contains { $0.contains("Unlock Playback Controls") } }

        /// As a viewer does it: Player Tools, Playback Settings, Playback
        /// Controls, Lock Controls. A page builds its rows as they scroll in.
        func lockControls() async throws {
            func lists(in view: UIView) -> [UIScrollView] {
                ((view as? UIScrollView).map { [$0] } ?? []) + view.subviews.flatMap(lists)
            }
            try #require(host.activate("Player Tools"))
            for row in ["Playback Settings", "Playback Controls", "Lock Controls"] {
                try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(8)) {
                    if host.activateMenu(row) { return true }
                    guard let panel = host.dockPanelFrame else { return false }
                    for list in lists(in: host.rootView)
                    where panel.insetBy(dx: -2, dy: -2).contains(UIAccessibility.convertToScreenCoordinates(list.bounds, in: list)) {
                        let end = max(0, list.contentSize.height - list.bounds.height)
                        list.setContentOffset(CGPoint(x: list.contentOffset.x, y: min(end, list.contentOffset.y + 60)), animated: false)
                    }
                    return false
                }, "\(row): \(host.menuText())")
            }
            try #require(await SwiftUIViewDiagnosticHost.waitUntil { showsUnlock && !host.accessibleText().contains("Forward \(skip) seconds") },
                         "\(host.accessibleText())")
        }

        /// What of Apple's player is mounted in this window.
        var applesSurfaces: [String] {
            func controllers(_ controller: UIViewController?) -> [UIViewController] {
                controller.map { [$0] + $0.children.flatMap(controllers) } ?? []
            }
            func views(_ view: UIView) -> [UIView] { [view] + view.subviews.flatMap(views) }
            return controllers(host.rootView.window?.rootViewController).filter { $0 is AVPlayerViewController }.map { "\(type(of: $0))" }
                + views(host.rootView).filter { $0 is AVPlayerSurfaceUIView }.map { "\(type(of: $0))" }
        }

        func expectsClose() { closing.value = true }
        var closes: Int { closing.count }

        var showsOpeningCard: Bool { host.accessibleText().contains { $0.contains("Opening video") } }

        func release(_ hold: Hold) { steps.withLock { _ = $0.held.remove(hold) } }

        func saved() async throws -> WatchHistory? {
            try await app.database.fetchWatchHistory(mediaId: "film", episodeId: request.episodeId)
        }

        /// What the player saved, once it counts as watched, or what there is
        /// after five seconds.
        func watched() async throws -> WatchHistory? {
            for _ in 0..<100 {
                if let history = try await saved(), history.isCompleted { return history }
                try await Task.sleep(for: .milliseconds(50))
            }
            return try await saved()
        }

        func close() {
            steps.withLock { $0.held = [] }
            closing.value = true
            host.close()
            server?.stop()
            for case let folder? in [folder, nextFolder, otherFolder] { try? FileManager.default.removeItem(at: folder) }
            UserDefaults.standard.removePersistentDomain(forName: domain)
        }
    }
    #endif

    @Test func aSkipThePictureNeverReachedIsWhereARecoveryResumes() throws {
        let owner = identity()
        var hold = PlayerSeekCheckpoint()
        #expect(hold.unreachedTarget(for: owner) == nil)
        let started = hold.begin(owner: owner, from: 217, to: 3_817)
        let request = try #require(started)
        #expect(hold.unreachedTarget(for: owner) == 3_817, "asked for, not yet shown")
        #expect(hold.unreachedTarget(for: identity()) == nil, "another title's or preparation's skip isn't ours")
        // The seek failed (no acknowledgement): the target still stands.
        hold.resolve(request, owner: owner, acknowledgedPosition: nil, tolerance: 0.05)
        #expect(hold.unreachedTarget(for: owner) == 3_817)
        // A later skip replaces it; landing there clears it.
        let restarted = hold.begin(owner: owner, from: 217, to: 900)
        let next = try #require(restarted)
        #expect(hold.unreachedTarget(for: owner) == 900)
        hold.resolve(next, owner: owner, acknowledgedPosition: 900.02, tolerance: 0.05)
        #expect(hold.unreachedTarget(for: owner) == nil, "reached: recoveries use the playing position again")

        // An unconfirmed skip stops steering recoveries after a while: a stall ten
        // minutes later must not rewind the film to it.
        _ = hold.begin(owner: owner, from: 100, to: 300)
        let now = ProcessInfo.processInfo.systemUptime
        #expect(hold.unreachedTarget(for: owner, now: now + 20) == 300)
        #expect(hold.unreachedTarget(for: owner, now: now + PlayerSeekCheckpoint.unreachedTargetLifetime + 5) == nil)
    }

    @Test func aSecondSeekCannotBorrowTheFirstTargetsClockOrReceipt() throws {
        let owner = identity()
        var hold = PlayerSeekCheckpoint()
        let initial = hold.begin(owner: owner, from: 26.5, to: 60)
        let replacement = hold.begin(owner: owner, from: 60, to: 47.5)
        let first = try #require(initial)
        let second = try #require(replacement)
        hold.resolve(first, owner: owner, acknowledgedPosition: 60, tolerance: 0.05)
        #expect(hold.heldPosition(for: owner) == 26.5)
        hold.resolve(second, owner: identity(), acknowledgedPosition: 47.5, tolerance: 0.05)
        #expect(hold.heldPosition(for: owner) == 26.5)
        hold.resolve(second, owner: owner, acknowledgedPosition: 47.5, tolerance: 0.05)
        #expect(hold.heldPosition(for: owner) == nil)
    }

    @Test func canceledOrNonfiniteReceiptCannotMarkTheTitleWatched() async throws {
        let owner = identity()
        var hold = PlayerSeekCheckpoint()
        let missingOwner = hold.begin(owner: nil, from: 26.5, to: 60)
        #expect(missingOwner == nil)
        let started = hold.begin(owner: owner, from: 26.5, to: 60)
        let request = try #require(started)
        hold.resolve(request, owner: owner, acknowledgedPosition: .nan, tolerance: 0.05)
        let stream = Fixtures.stream(url: "https://8.8.8.8/held", fileName: "Held.mp4")
        let saved = try #require(PlayerWatchProgressPolicy.makeSnapshot(mediaId: "series-tt3456789", episodeId: owner.episodeID,
            mediaTitle: "Held", stream: stream, currentTime: hold.heldPosition(for: owner) ?? 60, duration: 64))
        #expect(saved.progress == 26.5 && !saved.isCompleted)
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        try await database.saveWatchHistory(saved)
        let reopened = try #require(await database.fetchWatchHistory(mediaId: saved.mediaId, episodeId: saved.episodeId))
        #expect(WatchProgressResumePolicy.resumeTime(for: reopened) == 26.5)
        hold.reset()
        #expect(hold.heldPosition(for: owner) == nil)
    }

    @MainActor @Test func closingASessionDuringASeekKeepsTheDisplayedPosition() async throws {
        let stream = StreamInfo.nativeLocal(try NativeEngineFixtures.url("NativeMediaCombinedEpisodeChapters.mkv"))
        let opened = try await VPSessionFixture.openPaused(.init(stream: stream, start: 3))
        defer { opened.close() }
        let session = opened.session
        let owner = identity()
        let duration = session.duration
        try #require(session.hasDisplayedPicture && session.currentTime == 3)
        var checkpoint = PlayerSeekCheckpoint()
        let preview = 11.75
        let request = checkpoint.begin(owner: owner, from: session.currentTime, to: preview)
        var receipt: Bool?
        session.seek(to: preview) { finished in
            receipt = finished
            checkpoint.resolve(request, owner: owner, acknowledgedPosition: finished ? preview : nil, tolerance: 0.05)
        }
        // Close on this turn, before a displayed frame can acknowledge the seek.
        let closingPosition = checkpoint.heldPosition(for: owner) ?? preview
        session.shutdown()
        #expect(receipt == false && checkpoint.heldPosition(for: owner) == 3)
        let saved = try #require(PlayerWatchProgressPolicy.makeSnapshot(mediaId: "series", episodeId: owner.episodeID,
            mediaTitle: "Fixture", stream: stream, currentTime: closingPosition, duration: duration))
        #expect(saved.progress == 3 && !saved.isCompleted)
    }

    @Test func productionWritesReadTheProtectedClockBeforeTeardown() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let player = try String(contentsOf: root.appendingPathComponent("VPStudio/Views/Windows/Player/PlayerView.swift"), encoding: .utf8)
        let seek = try #require(player.range(of: "private func seek(to time:"))
        let clock = try #require(player.range(of: "let lastCheckpointPosition = stablePlaybackCheckpointTime", range: seek.upperBound..<player.endIndex))
        let hold = try #require(player.range(of: "let checkpoint = seekCheckpoint.begin(", range: clock.upperBound..<player.endIndex))
        let preview = try #require(player.range(of: "engine.currentTime = target", range: seek.upperBound..<player.endIndex))
        #expect(hold.lowerBound < preview.lowerBound)
        #expect(player.contains("if let held = seekCheckpoint.heldPosition(for: playbackCheckpointIdentity) { return held }"))
        #expect(player.contains("guard seekCheckpoint.heldPosition(for: playbackCheckpointIdentity) == nil else { return }"))
        let receipt = try #require(player.range(of: "session.seek(to: target) { finished in",
                                                range: preview.upperBound..<player.endIndex))
        let settle = try #require(player.range(of: "settleSeekCheckpoint(checkpoint, landedAt: finished ? target : nil)",
                                               range: receipt.upperBound..<player.endIndex))
        #expect(player[receipt.lowerBound..<settle.lowerBound].contains("ksPausedSeekRequestID == requestID"))
        #expect(player.contains("settleSeekCheckpoint(checkpoint, landedAt: landed ? time : nil)"))
        let closing = try #require(player.range(of: "let closingPosition = stablePlaybackCheckpointTime", options: .backwards))
        let pause = try #require(player.range(of: "layer.pause()", range: closing.upperBound..<player.endIndex))
        #expect(player.range(of: "persistCurrentWatchProgress(at: closingPosition)", range: pause.upperBound..<player.endIndex) != nil)
    }

    @MainActor @Test func nativePausedTicksCannotAdvancePastTheConfirmedFrame() throws {
        let owner = identity()
        let clock = PlayerNativePausedWatchClock()
        clock.record(26.5, owner: owner)
        clock.record(.nan, owner: owner)
        let paused = clock.time(for: owner, preparedStart: 15)
        #expect(paused == 26.5)
        #expect(!PlayerNativePausedWatchClock.agreesWithPausedCheckpoint(60, checkpoint: paused))
        #expect(PlayerNativePausedWatchClock.agreesWithPausedCheckpoint(26.51, checkpoint: paused))
        #expect(PlayerNativePausedWatchClock.agreesWithPausedCheckpoint(60, checkpoint: nil))

        // A second preparation of the same source has its own resume origin.
        #expect(clock.time(for: identity(), preparedStart: 12) == 12)
        #expect(clock.time(for: identity(), preparedStart: .infinity) == nil)
        clock.record(47.5, owner: owner)
        #expect(clock.time(for: owner, preparedStart: nil) == 47.5)
    }

    @Test func nativePausedClockGuardsBothPeriodicProgressAndClose() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let player = try String(contentsOf: root.appendingPathComponent("VPStudio/Views/Windows/Player/PlayerView.swift"), encoding: .utf8)
        let observerStart = try #require(player.range(of: "private func startObservingAVPlayer("))
        let observerEnd = try #require(player.range(of: "private func startAVPlayerStatusObservation(", range: observerStart.upperBound..<player.endIndex))
        let observer = player[observerStart.lowerBound..<observerEnd.lowerBound]
        #expect(observer.contains("if player.rate > 0, player.timeControlStatus == .playing, hasPlayedOnce"))
        #expect(observer.contains("checkpoint: nativePausedHLSWatchPosition(for: player)"))
        #expect(observer.contains("if canAdvanceWatchProgress {\n                    handlePlaybackProgressForAutoplay("))
        #expect(observer.contains("if canAdvanceWatchProgress, player.rate == 0, player.timeControlStatus == .paused,"))
        #expect(observer.contains("engine.duration > 0, newTime >= engine.duration, hasPlayedOnce, !engine.hasPlaybackEnded"))
        #expect(player.contains("if let player = avPlayer, let confirmed = nativePausedHLSWatchPosition(for: player) { return confirmed }"))
        #expect(player.contains("if landed {\n                #if os(visionOS)\n                rememberConfirmedNativeHLSPosition(for: player, time: time)"))
    }

    private func identity() -> PlaybackCheckpointIdentity {
        .init(streamID: "owned", episodeID: "s2e1", preparationID: UUID())
    }
}
