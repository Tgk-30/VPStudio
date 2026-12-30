import AVFoundation
import CoreVideo
import Foundation
import os
import Testing
@testable import VPStudio

/// The app's own player, where the chosen sound ends long before the picture. The film is 60 s of small pictures
/// (about 5 kB a second) with two silent soundtracks: the first to the end, the second to 11 s.
///
/// The read-ahead limits are made small, so that the reader reaches its hard limit about eight seconds past the end of
/// the sound. With the app's own limit (384 MB) the same needs that much film after it. The runs with the app's limits
/// read this small film to its end at once and show that nothing else in it stops the player.
///
/// Two more films, both silent: in `NativeSoundFarBehind.mkv` (70 s) the sound is stored 40 s of film behind its picture, in
/// `NativeSoundLongHole.mkv` (56 s) it is missing from 10 s to 44 s. They are read 30 s ahead, as over a network.
@Suite("Native engine where the sound ends", .serialized)
@MainActor
struct NativeEngineSoundEndsTests {
    private static let film = "NativeSoundEndsLongBefore.mkv"
    private static let whole: Int32 = 1, short: Int32 = 2
    private static let small = NativeEnginePipeline.Limits(videoBytes: 20_000, audioSeconds: 2, hardBytes: 40_000)

    enum Way: String, CaseIterable, Sendable { case playsAcrossTheEnd, startsPastTheEnd, choosesTheShortSoundPastItsEnd }

    @Test(.timeLimit(.minutes(1)), arguments: Way.allCases, [true, false])
    func theFilmGoesOnWithoutTheSoundThatEnded(way: Way, limitsAreSmall: Bool) async throws {
        let player = NativeEnginePlayer(muted: true)
        let view = try ContainerFixtures.mount(player.displayLayer)
        defer { player.close(); view.removeFromSuperview() }
        // Instead of 25 s: the time the player waits without any progress before it gives up.
        player.noProgressTimeout = 5
        let start = way == .playsAcrossTheEnd ? 8.0 : 20.0, goal = start + 8
        await player.open(try await ContainerFixtures.open(Self.film), at: start,
                          preferredAudio: way == .choosesTheShortSoundPastItsEnd ? Self.whole : Self.short,
                          limits: limitsAreSmall ? Self.small : .init())
        try #require(player.info?.audioTracks.count == 2)
        if way == .choosesTheShortSoundPastItsEnd {
            try #require(await NativeEngineFixtures.wait(8) { player.state == .playing && player.currentTime > start + 0.5 },
                         "\(player.diagnostics)")
            player.selectAudioTrack(Self.short)
        }
        try #require(player.info?.selectedAudio == Self.short)

        var place = player.currentTime, moved = Date(), longestStop = 0.0, stoppedAt = place
        _ = await NativeEngineFixtures.wait(25) {
            if player.currentTime > place + 0.01 { place = player.currentTime; moved = Date() }
            if Date().timeIntervalSince(moved) > longestStop { longestStop = Date().timeIntervalSince(moved); stoppedAt = place }
            if case .failed = player.state { return true }
            return place > goal
        }
        #expect(place > goal, """
            stood for \(String(format: "%.1f", longestStop)) s at \(String(format: "%.2f", stoppedAt)), \
            read to \(String(format: "%.1f", player.videoReadAhead.map { $0 + player.currentTime } ?? -1)) \(player.diagnostics)
            """)
    }

    /// Looking for sound that is over must not read the rest of the film into memory, neither where the system decodes
    /// the picture nor where the app does. Nobody takes pictures here, and all sound is taken.
    @Test(.timeLimit(.minutes(1)), arguments: [false, true])
    func theRestOfTheFilmIsNotReadForSoundThatIsOver(appDecodes: Bool) async throws {
        let input = try await ContainerFixtures.open(Self.film)
        let pipeline = NativeEnginePipeline(input: input, limits: Self.small, hardwareDecodingEnabled: !appDecodes)
        defer { pipeline.stop() }
        let opened = try await Task.detached { try pipeline.open(preferredAudio: Self.short) }.value
        try #require(opened.decodesVideo == appDecodes && opened.selectedAudio == Self.short)
        pipeline.setPlayhead(8)
        pipeline.start(at: 8)
        // The sound has been read to its end and taken, and then the reader has rested for a whole second.
        var restingSince: Date?
        let rests = await NativeEngineFixtures.wait(15) {
            while pipeline.audio.pop() != nil { pipeline.consumed() }
            guard (pipeline.bufferedUntil ?? 0) > 10.9, pipeline.isReaderResting, pipeline.audio.level.count == 0 else {
                restingSince = nil
                return false
            }
            let since = restingSince ?? Date()
            restingSince = since
            return Date().timeIntervalSince(since) >= 1
        }
        let edge = try #require(pipeline.videoBufferedUntil)
        // The hard limit is eight seconds of this film. Without it the reader would go on to 30 s past the sound, 41 s.
        #expect(rests && edge < 30, "read to \(edge) of 60 s, sound ended \(pipeline.audio.level.ended)")
    }

    // MARK: Sound that is away and comes back

    private static let ahead = NativeEnginePipeline.Limits(videoSecondsAhead: 30)

    /// What the player says about its sound: "away" and "back", in order.
    private final class Heard { var words: [String] = [] }

    private func makePlayer(noting heard: Heard) -> NativeEnginePlayer {
        let player = NativeEnginePlayer(muted: true)
        player.noProgressTimeout = 5
        player.trace = { line in
            let words = line.split(separator: " ")
            if words.count > 1, words[0] == "sound" { heard.words.append(String(words[1])) }
        }
        return player
    }

    /// As in the app: with a view that can be seen the clock also waits for the first picture.
    private func mountAsSeen(_ player: NativeEnginePlayer) throws -> NativeEngineVideoView {
        let view = try ContainerFixtures.mount(player.displayLayer)
        player.isSeen = { [weak view] in view?.isSeen ?? false }
        try #require(view.isSeen)
        return view
    }

    /// Plays to `goal` and gives the longest time the clock stood.
    private func longestStop(_ player: NativeEnginePlayer, to goal: Double, within seconds: Double) async -> Double {
        var place = player.currentTime, moved = Date(), longest = 0.0
        _ = await NativeEngineFixtures.wait(seconds) {
            if player.currentTime > place + 0.01 { place = player.currentTime; moved = Date() }
            longest = max(longest, Date().timeIntervalSince(moved))
            return place > goal
        }
        return longest
    }

    /// The film starts without the sound, which is not yet within reach. As soon as it is read the reader catches up with
    /// the picture. What is over by then is not heard late.
    @Test(.timeLimit(.minutes(1)))
    func soundStoredFarBehindItsPictureComesBackInStep() async throws {
        let heard = Heard(), player = makePlayer(noting: heard)
        let view = try mountAsSeen(player)
        defer { player.close(); view.removeFromSuperview() }
        await player.open(try await ContainerFixtures.open("NativeSoundFarBehind.mkv"), limits: Self.ahead)
        try #require(await NativeEngineFixtures.wait(8) { player.state == .playing }, "\(player.diagnostics)")
        #expect(player.firstAudioTime == nil && player.currentTime < 5)
        try #require(await NativeEngineFixtures.wait(25) { player.firstAudioTime != nil }, "\(player.diagnostics)")
        let place = player.currentTime, first = try #require(player.firstAudioTime)
        #expect(first > place - 0.6 && first < place + 1, "sound of \(first) handed over at \(place)")
        let stop = await longestStop(player, to: place + 4, within: 10)
        #expect(player.currentTime > place + 4 && stop < 2 && player.audioLead > 0, "stood \(stop) s \(player.diagnostics)")
        #expect(heard.words == ["away", "back"])
    }

    /// The same film after a jump: the sound's packets are met again, twenty seconds of film later. Such sound is waited for.
    @Test(.timeLimit(.minutes(1)))
    func soundThatIsOnlyLateIsWaitedFor() async throws {
        let heard = Heard(), player = makePlayer(noting: heard)
        let view = try mountAsSeen(player)
        defer { player.close(); view.removeFromSuperview() }
        await player.open(try await ContainerFixtures.open("NativeSoundFarBehind.mkv"), at: 20, limits: Self.ahead)
        try #require(await NativeEngineFixtures.wait(8) { player.state == .playing }, "\(player.diagnostics)")
        let first = try #require(player.firstAudioTime)
        #expect(abs(first - 20) < 0.05)
        _ = await longestStop(player, to: 21, within: 5)
        #expect(player.currentTime > 21 && heard.words.isEmpty, "\(heard.words) \(player.diagnostics)")
    }

    @Test(.timeLimit(.minutes(1)))
    func aHoleLongerThanTheReadAheadIsPlayedThroughAndTheSoundAfterItIsBack() async throws {
        let heard = Heard(), player = makePlayer(noting: heard)
        let view = try mountAsSeen(player)
        defer { player.close(); view.removeFromSuperview() }
        await player.open(try await ContainerFixtures.open("NativeSoundLongHole.mkv"), at: 12, limits: Self.ahead)
        try #require(await NativeEngineFixtures.wait(8) { player.state == .playing }, "\(player.diagnostics)")
        #expect(player.firstAudioTime == nil)
        player.setRate(2)
        let stop = await longestStop(player, to: 47, within: 35)
        #expect(player.currentTime > 47 && stop < 2, "stood \(stop) s \(player.diagnostics)")
        // The first packet after the hole keeps its own time, and the player's clock ran past it.
        let first = try #require(player.firstAudioTime)
        #expect(abs(first - 44.011) < 0.05 && player.audioLead > 0, "first sound \(first)")
        #expect(heard.words == ["away", "back"])
    }

    enum Return: String, CaseIterable, Sendable { case skipsBack, choosesTheWholeSound }

    /// Past the end of the short sound: a pause changes nothing, and a jump back or the other track has its sound at once.
    @Test(.timeLimit(.minutes(1)), arguments: Return.allCases)
    func theWayBackToSoundHasItAtOnce(way: Return) async throws {
        let heard = Heard(), player = makePlayer(noting: heard)
        let view = try mountAsSeen(player)
        defer { player.close(); view.removeFromSuperview() }
        await player.open(try await ContainerFixtures.open(Self.film), at: 20, preferredAudio: Self.short, limits: Self.small)
        try #require(await NativeEngineFixtures.wait(8) { player.state == .playing && player.currentTime > 20.5 },
                     "\(player.diagnostics)")
        player.pause()
        let paused = player.currentTime
        try await Task.sleep(for: .milliseconds(600))
        #expect(player.state == .paused && abs(player.currentTime - paused) < 0.2)
        player.play()
        _ = await longestStop(player, to: paused + 1, within: 5)
        try #require(player.currentTime > paused + 1, "\(player.diagnostics)")
        try #require(heard.words == ["away"] && player.pipeline?.soundIsAway == true)

        let goal: Double
        switch way {
        case .skipsBack: goal = 4; player.seek(to: goal)
        case .choosesTheWholeSound: goal = player.currentTime; player.selectAudioTrack(Self.whole)
        }
        // Not only once the sound has been read: until then the player waits for it.
        #expect(player.pipeline?.soundIsAway == false)
        try #require(await NativeEngineFixtures.wait(8) { player.state == .playing }, "\(player.diagnostics)")
        let first = try #require(player.firstAudioTime, "\(player.diagnostics)")
        #expect(abs(first - goal) < 0.2, "first sound \(first), wanted \(goal)")
        _ = await longestStop(player, to: goal + 2, within: 6)
        #expect(player.currentTime > goal + 2 && player.audioLead > 0 && heard.words == ["away", "back"],
                "\(heard.words) \(player.diagnostics)")
    }

    /// The film itself can choose its start (a chapter, a saved share of its length). Here that is half a second before the
    /// sound ends: less than the player wants before it begins.
    @Test(.timeLimit(.minutes(1)))
    func aStartTheFilmChoosesIsKnownWhenSoundIsLookedFor() async throws {
        let heard = Heard(), player = makePlayer(noting: heard)
        let view = try mountAsSeen(player)
        defer { player.close(); view.removeFromSuperview() }
        await player.open(try await ContainerFixtures.open(Self.film), preferredAudio: Self.short, limits: Self.small,
                          resolveStart: { _ in 10.5 })
        _ = await longestStop(player, to: 12, within: 10)
        #expect(player.currentTime > 12 && heard.words == ["away"], "\(heard.words) \(player.diagnostics)")
    }

    @Test(.timeLimit(.minutes(1)))
    func theEndIsReportedOnceWithoutTheSound() async throws {
        let heard = Heard(), player = makePlayer(noting: heard)
        let view = try mountAsSeen(player)
        defer { player.close(); view.removeFromSuperview() }
        player.setRate(2)
        await player.open(try await ContainerFixtures.open(Self.film), at: 40, preferredAudio: Self.short, limits: Self.small)
        var states: [NativeEnginePlayer.State] = []
        func look() { if states.last != player.state { states.append(player.state) } }
        _ = await NativeEngineFixtures.wait(25) { look(); return player.state == .ended }
        let after = Date()
        _ = await NativeEngineFixtures.wait(3) { look(); return Date().timeIntervalSince(after) > 1.5 }
        #expect(states.filter { $0 == .ended }.count == 1 && states.last == .ended, "\(states) \(player.diagnostics)")
        #expect(abs(player.currentTime - 60) < 0.3 && heard.words == ["away"], "\(heard.words) \(player.diagnostics)")
    }

    /// Takes twenty pictures ahead of its clock and shows only what the test puts there.
    private final class Screen: AVSampleBufferVideoRenderer, @unchecked Sendable {
        private let ahead = OSAllocatedUnfairLock(initialState: [CMTime]())
        private let picture = OSAllocatedUnfairLock<CVPixelBuffer?>(uncheckedState: nil)
        private var asking: DispatchSourceTimer?

        func show(_ new: CVPixelBuffer) { picture.withLockUnchecked { $0 = new } }
        override func displayedPixelBuffer() -> CVPixelBuffer? { picture.withLockUnchecked { $0 } }
        override var isReadyForMoreMediaData: Bool {
            let now = CMTimebaseGetTime(timebase)
            return ahead.withLock { $0.count { $0 > now } < 20 }
        }
        override func requestMediaDataWhenReady(on queue: DispatchQueue, using block: @escaping @Sendable () -> Void) {
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now(), repeating: .milliseconds(10))
            timer.setEventHandler { [weak self] in if self?.isReadyForMoreMediaData == true { block() } }
            asking = timer
            timer.resume()
        }
        override func stopRequestingMediaData() { asking?.cancel(); asking = nil }
        override func enqueue(_ sampleBuffer: CMSampleBuffer) {
            let time = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
            ahead.withLock { $0.append(time) }
        }
        override func flush(removingDisplayedImage: Bool, completionHandler handler: (@Sendable () -> Void)? = nil) {
            ahead.withLock { $0 = [] }
            handler?()
        }
        // What the engine says about the order of its pictures is not looked at here.
        override func __expectMinimumUpcomingSampleBufferPresentationTime(_ time: CMTime) {}
        override func __expectMonotonicallyIncreasingUpcomingSampleBufferPresentationTimes() {}
    }

    /// Sound that is away gives no leave to start: the clock still waits for the first picture. The engine's clock for waits
    /// stands still here, so it cannot have waited in vain.
    @Test(.timeLimit(.minutes(1)))
    func withoutItsSoundTheFilmStillWaitsForItsFirstPicture() async throws {
        let heard = Heard(), player = makePlayer(noting: heard), screen = Screen()
        let still = ProcessInfo.processInfo.systemUptime
        player.machineClock = { still }
        player.attachVideoRenderer(screen)
        defer { player.close() }
        await player.open(try await ContainerFixtures.open(Self.film), at: 20, preferredAudio: Self.short, limits: Self.small)
        try #require(await NativeEngineFixtures.wait(10) { heard.words == ["away"] }, "\(player.diagnostics)")
        try await Task.sleep(for: .milliseconds(500))
        #expect(player.state == .buffering && player.currentTime == 20, "no picture yet: \(player.diagnostics)")
        var picture: CVPixelBuffer?
        CVPixelBufferCreate(nil, 16, 16, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, nil, &picture)
        screen.show(try #require(picture))
        #expect(await NativeEngineFixtures.wait(8) { player.state == .playing && player.currentTime > 20.5 }, "\(player.diagnostics)")
        #expect(heard.words == ["away"])
    }

    /// Read over the network to its true end, the film did not lose its connection there: only its sound stops at 11 s.
    @Test(.timeLimit(.minutes(1)))
    func theEndOfTheFileIsNoLostConnection() async throws {
        let server = try NativeMediaRangeFixtureServer(media: Data(contentsOf: NativeEngineFixtures.url(Self.film)))
        defer { server.stop() }
        let stream = Fixtures.stream(url: try server.start().absoluteString, codec: .h264, fileName: "Movie.mkv")
            .markingTrustedConfiguredServerURL()
        let pipeline = NativeEnginePipeline(input: try await NativeEngineSource.openTask(stream).value, limits: .init())
        defer { pipeline.stop() }
        let opened = try await Task.detached { try pipeline.open(preferredAudio: Self.short) }.value
        try #require(opened.durationFromStreams && opened.selectedAudio == Self.short)
        pipeline.setPlayhead(8)
        pipeline.start(at: 8)
        try #require(await NativeEngineFixtures.wait(15) { pipeline.video.level.ended && pipeline.audio.level.ended })
        #expect((pipeline.videoBufferedUntil ?? 0) > 59 && pipeline.currentFailure == nil, "\(String(describing: pipeline.currentFailure))")
    }
}
