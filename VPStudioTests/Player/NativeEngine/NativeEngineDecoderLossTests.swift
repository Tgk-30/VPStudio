import AVFoundation
import Foundation
import Testing
@testable import VPStudio

/// The system takes the video decoder away when the app leaves the display. The renderer then reports a failure and asks
/// for a flush (F29: the headset came off, and the film ended in the failure screen). The simulator never takes it away, so
/// a stand-in reports it here; the flush and the film are real.
@Suite("Native engine decoder loss", .serialized)
@MainActor
struct NativeEngineDecoderLossTests {
    /// As unkind as the real renderer may be: the first look sees a plain failure, so does every look during a flush, the
    /// failure stays a moment after the flush has reported back, and a flush before the system gives the decoder back
    /// helps nothing, though the renderer looks well until it is given a picture.
    private final class Decoder: @unchecked Sendable {
        private let lock = NSLock()
        private var isLost = false, isFlushing = false, flushes = 0, firstLook = false, goodLooks = 0
        private var returnsAt: TimeInterval = 0, staysUntil: TimeInterval = 0, plainAfterwards = false, looksWell = 0
        private var needsPicture = false
        private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }
        var flushCount: Int { lock.withLock { flushes } }
        var isAway: Bool { lock.withLock { isLost } }

        /// - Parameter plainAfterwards: after a flush it no longer asks for one, it has just failed.
        /// - Parameter looksWell: looks after a vain flush that see nothing wrong.
        /// - Parameter onceGivenAPicture: they count from the first picture; without one nothing is ever wrong.
        func lose(for seconds: TimeInterval = 0, plainAfterwards: Bool = false, looksWell: Int = 4, onceGivenAPicture: Bool = false) {
            lock.withLock {
                isLost = true; firstLook = true; flushes = 0; goodLooks = 0; staysUntil = 0
                returnsAt = now + seconds; self.plainAfterwards = plainAfterwards; self.looksWell = looksWell
                needsPicture = onceGivenAPicture
            }
        }
        func flushBegins() { lock.withLock { isFlushing = true; flushes += 1 } }
        func flushed() {
            lock.withLock {
                isFlushing = false
                guard isLost else { return }
                staysUntil = now + 0.12
                if now >= returnsAt { isLost = false } else { goodLooks = looksWell }
            }
        }
        func look(pictures: Int) -> NativeEnginePlayer.RendererTrouble {
            lock.withLock {
                let plain = NativeEnginePlayer.RendererTrouble.failed("Operation Interrupted")
                if isFlushing { return plain }
                guard isLost || now < staysUntil else { return .none }
                if firstLook { firstLook = false; return plain }
                if isLost, now >= staysUntil, needsPicture, flushes > 0, pictures == 0 { return .none }
                if isLost, now >= staysUntil, goodLooks > 0 { goodLooks -= 1; return .none }
                return plainAfterwards && flushes > 0 ? plain : .needsFlush("Operation Interrupted")
            }
        }
    }

    @MainActor
    private struct Stage {
        let player = NativeEnginePlayer(muted: true)
        let decoder = Decoder()
        let place = 30.0

        /// `picturesTake`: how long after a flush began the renderer gets its first picture, as on a slow link.
        init(autoplay: Bool, flushTakes delay: Double = 0, picturesTake late: Double = 0) async throws {
            let decoder = self.decoder
            player.rendererTrouble = { [weak player = self.player] _ in decoder.look(pictures: player?.enqueuedVideoFrames ?? 0) }
            player.flushVideo = { [weak player = self.player] renderer, done in
                decoder.flushBegins()
                if late > 0 {
                    // On the main queue before the flush reports back, so the pictures' queue is held first.
                    DispatchQueue.main.async { MainActor.assumeIsolated { player?.askVideoRenderer { _ in Thread.sleep(forTimeInterval: late) } } }
                }
                renderer.flush(removingDisplayedImage: false) {
                    DispatchQueue.global().asyncAfter(deadline: .now() + delay) { decoder.flushed(); done() }
                }
            }
            player.mayDecode = { true }
            try await open(autoplay: autoplay)
            let player = self.player, start = place
            try #require(await NativeEngineFixtures.wait(10) {
                autoplay ? player.state == .playing && player.currentTime > start + 0.5 : player.state == .paused
            }, "\(player.diagnostics)")
        }

        func open(autoplay: Bool) async throws {
            await player.open(try await ContainerFixtures.open("NativeSeekSixMinutesSilent.mkv"), at: place, autoplay: autoplay)
        }
    }

    @Test func aPlayingFilmGoesOnFromItsPicture() async throws {
        let stage = try await Stage(autoplay: true)
        defer { stage.player.close() }
        let place = stage.player.currentTime
        stage.decoder.lose()
        #expect(await NativeEngineFixtures.wait(10) { stage.player.state == .playing && stage.player.currentTime > place + 1 },
                "\(stage.player.state) at \(stage.player.currentTime), lost at \(place)")
        #expect(stage.decoder.flushCount == 1)
        #expect(stage.player.currentTime < place + 4)
    }

    @Test func aPausedFilmStaysPausedAtItsPlace() async throws {
        let stage = try await Stage(autoplay: false)
        defer { stage.player.close() }
        stage.decoder.lose()
        #expect(await NativeEngineFixtures.wait(10) { stage.decoder.flushCount == 1 && stage.player.state == .paused },
                "\(stage.player.state)")
        #expect(abs(stage.player.currentTime - stage.place) < 0.05)
        stage.player.play()
        #expect(await NativeEngineFixtures.wait(10) { stage.player.currentTime > stage.place + 0.5 })
    }

    /// Off the display a flush would only fail again. The place is kept for as long as it takes, and the trace says so once,
    /// and names the return.
    @Test func offTheDisplayTheFilmWaits() async throws {
        let stage = try await Stage(autoplay: true)
        defer { stage.player.close() }
        var isShown = false, lines: [String] = []
        stage.player.mayDecode = { isShown }
        stage.player.noProgressTimeout = 1
        let place = stage.player.currentTime
        stage.player.trace = { lines.append($0) }
        stage.decoder.lose()
        try await Task.sleep(for: .seconds(3))
        #expect(stage.player.state == .buffering && stage.decoder.flushCount == 0, "\(stage.player.state), \(stage.decoder.flushCount) flushes")
        #expect(lines.count == 2, "\(lines)")
        #expect(lines.last?.hasPrefix("video decoder waits off the display app=") == true, "\(lines)")
        #expect(stage.player.synchronizer.rate == 0, "sound without a picture")
        #expect(stage.player.isWaitingForDecoder)
        let lost = try #require(lines.first)
        #expect(lost.hasPrefix("video decoder lost app=") && lost.contains(" film=playing ") && lost.hasSuffix(" asked=true reason: Operation Interrupted"), "\(lost)")
        let written = try #require(Self.place(in: lost), "\(lost)")
        #expect(abs(written - place) < 0.4, "\(lost), was at \(place)")
        isShown = true
        #expect(await NativeEngineFixtures.wait(10) { stage.player.state == .playing && stage.player.currentTime > place + 1 })
        try #require(lines.count > 3, "\(lines)")
        #expect(lines[2].hasPrefix("video decoder on the display again app="), "\(lines)")
        let again = lines[3]
        #expect(again.hasPrefix("video decoder asked for again") && again.hasSuffix(" try=1"), "\(again)")
        #expect(abs((Self.place(in: again) ?? 0) - place) < 0.4, "the clock ran on without pictures: \(again)")
        #expect(await NativeEngineFixtures.wait(5) { !stage.player.isWaitingForDecoder }, "it goes on, and still counts as waiting")
    }

    /// One decimal: the trace hides longer runs of digits.
    private static func place(in line: String) -> Double? {
        guard let text = line.components(separatedBy: " place=").last?.split(separator: " ").first,
              text.split(separator: ".").last?.count == 1 else { return nil }
        return Double(text)
    }

    /// The app is back before the system gives the decoder back. A film must not end over that second or two. Half a second
    /// after each vain try the renderer still looks well, so the film starts and stops again; every try goes back to one place.
    @Test(arguments: [false, true])
    func aDecoderThatComesBackLateIsWaitedFor(plainAfterwards: Bool) async throws {
        let stage = try await Stage(autoplay: true)
        defer { stage.player.close() }
        let place = stage.player.currentTime
        var lines: [String] = []
        stage.player.trace = { lines.append($0) }
        stage.decoder.lose(for: 3, plainAfterwards: plainAfterwards, looksWell: 10)
        #expect(await NativeEngineFixtures.wait(15) { stage.player.state == .playing && stage.player.currentTime > place + 1.5 },
                "\(stage.player.state) at \(stage.player.currentTime), lost at \(place)")
        #expect((3...5).contains(stage.decoder.flushCount), "\(stage.decoder.flushCount) flushes")
        let places = lines.compactMap(Self.place(in:))
        #expect(places.count == stage.decoder.flushCount + 1 && Set(places).count == 1, "\(lines)")
        #expect(abs((places.first ?? 0) - place) < 0.4, "\(lines), was at \(place)")
    }

    /// A renderer that soon fails again: the clock never starts for it, so nothing is heard without a picture.
    @Test func aTryInVainIsNotHeard() async throws {
        let stage = try await Stage(autoplay: true)
        defer { stage.player.close() }
        let decoder = stage.decoder, player = stage.player, place = player.currentTime
        decoder.lose(for: 2.5, looksWell: 2)
        var starts = 0
        #expect(await NativeEngineFixtures.wait(15) {
            if decoder.flushCount > 0, decoder.isAway, player.state == .playing { starts += 1 }
            return !decoder.isAway && player.state == .playing && player.currentTime > place + 1
        }, "\(player.state)")
        #expect(starts == 0 && decoder.flushCount >= 3, "\(starts) looks at a film that plays, \(decoder.flushCount) flushes")
    }

    /// The same on a slow link: the picture comes 0.6 s after the flush, long after the sound, and only then does the renderer
    /// fail again. The looks before the picture say nothing.
    @Test func aTryInVainIsNotHeardWhenThePictureComesLate() async throws {
        let stage = try await Stage(autoplay: true, picturesTake: 0.6)
        defer { stage.player.close() }
        let decoder = stage.decoder, player = stage.player, place = player.currentTime
        decoder.lose(for: 2.5, looksWell: 2, onceGivenAPicture: true)
        var starts = 0
        #expect(await NativeEngineFixtures.wait(15) {
            if decoder.flushCount > 0, decoder.isAway, player.state == .playing { starts += 1 }
            return !decoder.isAway && player.state == .playing && player.currentTime > place + 1
        }, "\(player.state)")
        #expect(starts == 0 && decoder.flushCount >= 3, "\(starts) looks at a film that plays, \(decoder.flushCount) flushes")
    }

    @Test func aPauseDuringTheWaitStays() async throws {
        let stage = try await Stage(autoplay: true)
        defer { stage.player.close() }
        let decoder = stage.decoder, player = stage.player, place = player.currentTime
        decoder.lose(for: 2.5)
        try #require(await NativeEngineFixtures.wait(5) { decoder.flushCount == 1 })
        player.pause()
        #expect(await NativeEngineFixtures.wait(10) { !decoder.isAway && player.state == .paused }, "\(player.state)")
        #expect(await !NativeEngineFixtures.wait(0.5) { player.state != .paused }, "\(player.state)")
        #expect(abs(player.currentTime - place) < 0.4, "\(player.currentTime), lost at \(place)")
        player.play()
        #expect(await NativeEngineFixtures.wait(10) { player.currentTime > place + 1 })
    }

    @Test func aJumpDuringTheWaitGoesWhereItWasAsked() async throws {
        let stage = try await Stage(autoplay: true)
        defer { stage.player.close() }
        let decoder = stage.decoder, player = stage.player
        decoder.lose(for: 2.5)
        try #require(await NativeEngineFixtures.wait(5) { decoder.flushCount == 1 })
        player.seek(to: 90)
        #expect(await NativeEngineFixtures.wait(10) { !decoder.isAway && player.state == .playing && player.currentTime > 90.2 },
                "\(player.state) at \(player.currentTime)")
        #expect(player.currentTime < 92)
    }

    enum Between { case nothing, anOpen, anAbsence }

    /// The film ends with the renderer's own reason, but only after every try. An open, an absence and a jump out of the
    /// failure give it all of them again. The clock runs five times as fast here, so that the tries follow each other sooner.
    @Test(arguments: [Between.nothing, Between.anOpen, Between.anAbsence])
    func aDecoderThatNeverComesBackEndsTheFilm(between: Between) async throws {
        let stage = try await Stage(autoplay: true)
        defer { stage.player.close() }
        let all = NativeEnginePlayer.decoderTriesAllowed, began = ProcessInfo.processInfo.systemUptime
        stage.player.machineClock = { began + (ProcessInfo.processInfo.systemUptime - began) * 5 }
        var lines: [String] = []
        stage.player.trace = { lines.append($0) }
        stage.decoder.lose(for: 1_000)
        var before = 0
        if between != .nothing {
            try #require(await NativeEngineFixtures.wait(20) { stage.decoder.flushCount >= 10 }, "\(stage.player.state)")
            before = stage.decoder.flushCount
            if between == .anOpen {
                try await stage.open(autoplay: true)
            } else {
                stage.player.mayDecode = { false }
                try await Task.sleep(for: .seconds(1))
                stage.player.mayDecode = { true }
            }
        }
        #expect(await NativeEngineFixtures.wait(40) { stage.player.state == .failed(NativeEnginePlayer.decoderWithheld) }, "\(stage.player.state)")
        #expect(lines.filter { $0.hasPrefix("video decoder not given back tries=\(all) reason: Operation Interrupted") }.count == 1, "\(lines.suffix(3))")
        // A last try can fall between the count and the open or the absence.
        let tries = stage.decoder.flushCount - before
        #expect((between == .nothing ? all...all : all...(all + 1)).contains(tries), "\(tries) tries")
        guard between == .nothing else { return }
        stage.player.seek(to: 60)
        #expect(await NativeEngineFixtures.wait(40) { stage.player.state == .failed(NativeEnginePlayer.decoderWithheld) }, "\(stage.player.state)")
        // The jump's own flush, then the tries.
        #expect(stage.decoder.flushCount - tries == all + 1, "\(stage.decoder.flushCount - tries) flushes")
    }

    /// The failure screen is up: what the renderer says later must not start the film behind it.
    @Test func anotherFailureEndsTheFilmForGood() async throws {
        let stage = try await Stage(autoplay: true)
        defer { stage.player.close() }
        let decoder = stage.decoder
        stage.player.rendererTrouble = { _ in .failed("broken") }
        #expect(await NativeEngineFixtures.wait(5) { stage.player.state == .failed("broken") }, "\(stage.player.state)")
        decoder.lose()
        stage.player.rendererTrouble = { _ in decoder.look(pictures: 1) }
        #expect(await !NativeEngineFixtures.wait(1.5) { stage.player.state != .failed("broken") }, "\(stage.player.state)")
        #expect(decoder.flushCount == 0)
    }

    /// The viewer jumps, and the flush of that jump takes half a second.
    @Test func aFailureSeenDuringAFlushIsNotBelieved() async throws {
        let stage = try await Stage(autoplay: true, flushTakes: 0.5)
        defer { stage.player.close() }
        stage.player.seek(to: 90)
        #expect(await NativeEngineFixtures.wait(10) { stage.player.state == .playing && stage.player.currentTime > 90.5 },
                "\(stage.player.state) at \(stage.player.currentTime)")
    }

    /// A failure is seen, then the viewer jumps, and the jump's flush is over before the next look. Two looks in a row,
    /// but not at one failure.
    @Test func looksOnBothSidesOfAFlushDoNotAddUp() async throws {
        let stage = try await Stage(autoplay: true)
        defer { stage.player.close() }
        let player = stage.player
        player.flushVideo = { _, done in done() }
        var looks = 0
        player.rendererTrouble = { _ in
            looks += 1
            if looks == 1 { Task { @MainActor in player.seek(to: 90) } }
            return looks <= 2 ? .failed("Operation Interrupted") : .none
        }
        #expect(await NativeEngineFixtures.wait(10) { player.state == .playing && player.currentTime > 90.5 },
                "\(player.state) at \(player.currentTime)")
    }

    @Test func whatTheRendererSaysIsReadRight() {
        let interrupted = NSError(domain: AVFoundationErrorDomain, code: AVError.Code.operationInterrupted.rawValue)
        let broken = NSError(domain: AVFoundationErrorDomain, code: AVError.Code.decodeFailed.rawValue)
        #expect(NativeEnginePlayer.trouble(error: interrupted, asksForFlush: true) == .needsFlush("\(interrupted)", asked: true))
        #expect(NativeEnginePlayer.trouble(error: interrupted, asksForFlush: false) == .needsFlush("\(interrupted)", asked: false))
        #expect(NativeEnginePlayer.trouble(error: broken, asksForFlush: true) == .needsFlush("\(broken)", asked: true))
        #expect(NativeEnginePlayer.trouble(error: broken, asksForFlush: false) == .failed("\(broken)"))
        #expect(NativeEnginePlayer.feedsPicture(status: .rendering, ready: true))
        #expect(!NativeEnginePlayer.feedsPicture(status: .failed, ready: true))
        #expect(!NativeEnginePlayer.feedsPicture(status: .rendering, ready: false))
    }
}
