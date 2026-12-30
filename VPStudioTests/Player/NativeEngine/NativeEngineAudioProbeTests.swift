import AVFoundation
import CoreMedia
import Foundation
import Testing
@testable import VPStudio

/// The trace that says, from a device log, whether the sound handed to the
/// audio renderer was already damaged.
@Suite("VPStudio Player audio feed probe")
struct NativeEngineAudioProbeTests {
    private func buffer(start: Int64, frames: Int, channels: Int = 6, rate: Int = 48_000,
                        fill: (Int, Int) -> Float) throws -> CMSampleBuffer {
        var asbd = AudioStreamBasicDescription(mSampleRate: Float64(rate), mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked, mBytesPerPacket: UInt32(channels) * 4,
            mFramesPerPacket: 1, mBytesPerFrame: UInt32(channels) * 4, mChannelsPerFrame: UInt32(channels),
            mBitsPerChannel: 32, mReserved: 0)
        var description: CMAudioFormatDescription?
        try #require(CMAudioFormatDescriptionCreate(allocator: kCFAllocatorDefault, asbd: &asbd, layoutSize: 0, layout: nil,
            magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &description) == noErr)
        var pcm = [Float](repeating: 0, count: frames * channels)
        for frame in 0..<frames { for channel in 0..<channels { pcm[frame * channels + channel] = fill(frame, channel) } }
        let bytes = pcm.count * 4
        var block: CMBlockBuffer?
        try #require(CMBlockBufferCreateWithMemoryBlock(allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: bytes,
            blockAllocator: kCFAllocatorDefault, customBlockSource: nil, offsetToData: 0, dataLength: bytes,
            flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block) == kCMBlockBufferNoErr)
        let created = try #require(block)
        try pcm.withUnsafeBytes { raw in
            try #require(CMBlockBufferReplaceDataBytes(with: raw.baseAddress!, blockBuffer: created, offsetIntoDestination: 0,
                                                       dataLength: bytes) == kCMBlockBufferNoErr)
        }
        var sample: CMSampleBuffer?
        try #require(CMAudioSampleBufferCreateReadyWithPacketDescriptions(allocator: kCFAllocatorDefault, dataBuffer: created,
            formatDescription: try #require(description), sampleCount: frames,
            presentationTimeStamp: CMTime(value: start, timescale: CMTimeScale(rate)), packetDescriptions: nil,
            sampleBufferOut: &sample) == noErr)
        return try #require(sample)
    }

    private func report(_ probe: NativeEngineAudioProbe) throws -> String {
        try #require(probe.takeReport(every: 0, pictures: 0, volume: 1, rendererReady: false, rendererFailed: false))
    }

    @Test func cleanContiguousSoundReportsNothingWrong() throws {
        let probe = NativeEngineAudioProbe()
        // Ten 512-frame DTS-sized buffers of a continuous 440 Hz tone at half scale.
        for index in 0..<10 {
            probe.note(try buffer(start: Int64(index * 512), frames: 512) { frame, _ in
                0.5 * sin(2 * .pi * 440 * Float(index * 512 + frame) / 48_000)
            })
        }
        let line = try report(probe)
        #expect(line.contains("buffers=10") && line.contains("ch=6") && line.contains("rate=48000"))
        #expect(line.contains("over=0") && line.contains("bad=0") && line.contains("gaps=0") && line.contains("jumps=0"))
        #expect(line.contains("peak=0.500") && line.contains("silent=0") && line.contains("starved=0"))
        #expect(!IndexerLogSanitizer.redactedMessage(line).contains("REDACTED"), "the trace must survive the log sanitizer")
    }

    @Test func gapsOverlapsClicksClippingAndBadValuesAreEachCounted() throws {
        let probe = NativeEngineAudioProbe()
        probe.note(try buffer(start: 0, frames: 512) { _, _ in 0.1 })
        probe.note(try buffer(start: 512 + 48, frames: 512) { _, _ in 0.1 })          // 1 ms hole
        probe.note(try buffer(start: 1_072 - 20, frames: 512) { _, _ in 0.1 })         // 20-frame overlap
        var line = try report(probe)
        #expect(line.contains("gaps=2") && line.contains("maxGap=48"))

        probe.resetJoin()
        probe.note(try buffer(start: 0, frames: 512) { _, _ in 0.9 })
        probe.note(try buffer(start: 512, frames: 512) { _, _ in -0.9 })                // abutting, but a click
        probe.note(try buffer(start: 1_024, frames: 512) { frame, channel in frame == 3 && channel == 0 ? 1.7 : -0.9 })
        probe.note(try buffer(start: 1_536, frames: 512) { frame, _ in frame == 0 ? .nan : 0 })
        probe.noteStarved()
        line = try report(probe)
        #expect(line.contains("gaps=0") && line.contains("jumps=1"), "\(line)")
        #expect(line.contains("over=1") && line.contains("peak=1.700") && line.contains("bad=6") && line.contains("starved=1"), "\(line)")
    }

    @Test func aSeekIsNotCountedAsAGap() throws {
        let probe = NativeEngineAudioProbe()
        probe.note(try buffer(start: 0, frames: 512) { _, _ in 0.2 })
        probe.resetJoin()
        probe.note(try buffer(start: 480_000, frames: 512) { _, _ in -0.6 })
        let line = try report(probe)
        #expect(line.contains("gaps=0") && line.contains("jumps=0"), "\(line)")
    }

    // MARK: What only a headset log can show

    /// E-AC-3 goes to the system still packed. The trace only counted those
    /// buffers, so a hole between them could not be seen. Decoded nowhere and
    /// given to no player here.
    @Test func soundPassedOnPackedShowsItsHolesToo() async throws {
        let (pipeline, _) = try await NativeEngineFixtures.pipeline("NativeMediaEAC3.mkv")
        defer { pipeline.stop() }
        try #require(pipeline.usesPassthrough)
        pipeline.start(at: 0)
        try #require(await NativeEngineFixtures.wait(10) { pipeline.audio.level.count >= 12 })
        let units = try (0..<12).map { _ in
            let popped = pipeline.audio.pop()
            return try #require(popped)
        }
        let probe = NativeEngineAudioProbe()
        units.forEach(probe.note)
        var line = try report(probe)
        #expect(line.contains("buffers=12 ch=6 rate=48000") && line.contains("packed=12"), "\(line)")
        #expect(line.contains("fed=0.38s") && line.contains("gaps=0 maxGap=0"), "\(line)")

        probe.resetJoin()
        for (index, unit) in units.enumerated() where index != 5 { probe.note(unit) }
        line = try report(probe)
        #expect(line.contains("gaps=1 maxGap=1536"), "one 32 ms unit is missing: \(line)")

        // A jump in the film is not a hole.
        probe.resetJoin()
        probe.note(units[0]); probe.resetJoin(); probe.note(units[9])
        line = try report(probe)
        #expect(line.contains("gaps=0"), "\(line)")
    }

    @Test func onlyAClockThatLeavesRealTimeStumbles() {
        var watch = NativeEngineAudioProbe.ClockWatch()
        /// Looks every 50 ms, the film `ahead` of where it should be.
        func looks(_ range: Range<Int>, rate: Double = 1, ahead: Double = 0) -> [Double] {
            range.compactMap { watch.look(film: 100 + Double($0) * 0.05 * rate + ahead, machine: 7_000 + Double($0) * 0.05, rate: rate) }
        }
        #expect(looks(0..<100).isEmpty)
        // Once behind, it stays behind: that is one stumble, not many.
        let behind = looks(100..<200, ahead: -0.04)
        #expect(behind.count == 1 && abs((behind.first ?? 0) + 0.04) < 0.000_1, "\(behind)")
        #expect(looks(200..<300, ahead: -0.037).isEmpty, "3 ms is within the reading's own error")
        // A look that comes late says nothing about the film.
        #expect(watch.look(film: 100 + 400 * 0.05 - 0.037, machine: 7_000 + 400 * 0.05, rate: 1) == nil)
        // Another speed, and a clock that takes a moment to start.
        watch.restart()
        #expect(looks(400..<405, rate: 1.5, ahead: -3).isEmpty)
        #expect(looks(405..<500, rate: 1.5).isEmpty, "the first half second after a start is left alone")
        // A film that stands still stumbles at every look.
        watch.restart()
        let still = (0..<40).compactMap { watch.look(film: 50, machine: 8_000 + Double($0) * 0.05, rate: 1) }
        #expect(still.count >= 28 && still.allSatisfy { abs($0 + 0.05) < 0.000_1 }, "\(still)")
    }

    @MainActor @Test func soundTheSystemThrewAwayIsCountedForItsOwnPlayerOnly() throws {
        let player = NativeEnginePlayer(muted: true), other = NativeEnginePlayer(muted: true)
        defer { player.close(); other.close() }
        #expect(player.feedReport(every: 0) == nil, "nothing happened yet")
        let name = Notification.Name.AVSampleBufferAudioRendererWasFlushedAutomatically
        NotificationCenter.default.post(name: name, object: player.audioRenderer)
        NotificationCenter.default.post(name: name, object: player.audioRenderer)
        let line = try #require(player.feedReport(every: 0))
        #expect(line.contains("emptied=2") && line.hasSuffix("volume=0.00"), "\(line)")
        #expect(other.feedReport(every: 0) == nil)
        #expect(player.feedReport(every: 0) == nil, "each line starts from nothing")
    }

    @MainActor @Test func theSystemsOwnCountOfDroppedPicturesIsSaidPerLine() throws {
        let player = NativeEnginePlayer(muted: true)
        defer { player.close() }
        let lines = TraceLines()
        for (due, dropped) in [(240, 3), (360, 3), (24, 1)] {
            player.askShownPictures = { _, answer in answer(.init(due: due, dropped: dropped)) }
            player.reportShownPictures { lines.append($0) }
        }
        #expect(lines.all == ["window pictures due=240 dropped=3", "window pictures due=120 dropped=0",
                              "window pictures due=24 dropped=1"], "totals that went back start from nothing: \(lines.all)")
        // Another screen has its own totals.
        player.attachVideoRenderer(AVSampleBufferVideoRenderer())
        player.askShownPictures = { _, answer in answer(.init(due: 100, dropped: 2)) }
        player.reportShownPictures { lines.append($0) }
        #expect(lines.all.last == "window pictures due=100 dropped=2")
        #expect(lines.all.allSatisfy { !IndexerLogSanitizer.redactedMessage($0).contains("REDACTED") })
    }

    @MainActor @Test func aSystemWithoutThatCountIsReportedAsSuch() {
        let player = NativeEnginePlayer(muted: true)
        defer { player.close() }
        let lines = TraceLines()
        player.askShownPictures = { _, answer in answer(nil) }
        player.reportShownPictures { lines.append($0) }
        #expect(lines.all == ["window pictures not offered"])
    }

    /// The counters at work in a film: pictures handed to the window, also
    /// after a jump, and a clock moved by something other than the engine.
    @MainActor @Test func aFilmsLineCountsItsPicturesAndAClockSomebodyElseMoved() async throws {
        // Digital silence only.
        let input = try await NativeEngineFixtures.input("NativeSeekSixMinutesSilent.mkv")
        let player = NativeEnginePlayer(muted: true)
        defer { player.close() }
        player.reportInterval = .infinity
        await player.open(input)
        try #require(await NativeEngineFixtures.wait(15) { player.state == .playing }, "\(player.diagnostics)")
        func number(_ word: String, in line: String) -> Int? {
            line.components(separatedBy: " ").first { $0.hasPrefix(word + "=") }
                .flatMap { Int($0.dropFirst(word.count + 1).replacingOccurrences(of: "ms", with: "")) }
        }
        // Past the first half second, in which the clock isn't judged.
        try #require(await NativeEngineFixtures.wait(10) { player.currentTime > 1 }, "\(player.diagnostics)")
        var line = try #require(player.feedReport(every: 0))
        #expect(try #require(number("pictures", in: line)) >= 12, "twelve a second: \(line)")

        // Twice to the same place: a count that began again at each jump would
        // say the second time that nothing was handed over.
        for _ in 0..<2 {
            player.seek(to: 60)
            try #require(await NativeEngineFixtures.wait(15) { player.state == .playing && player.currentTime > 61 }, "\(player.diagnostics)")
            line = try #require(player.feedReport(every: 0))
            #expect(try #require(number("pictures", in: line)) >= 12, "\(line)")
            #expect(abs(try #require(number("worst", in: line))) < 1_000, "the engine moved the clock itself: \(line)")
        }
        player.synchronizer.setRate(1, time: CMTimeAdd(player.synchronizer.currentTime(), CMTime(value: 300, timescale: 1_000)))
        try #require(await NativeEngineFixtures.wait(3) { player.currentTime > 62.3 }, "\(player.diagnostics)")
        line = try #require(player.feedReport(every: 0))
        #expect(try #require(number("pictures", in: line)) > 0, "\(line)")
        #expect(try #require(number("stumbles", in: line)) >= 1, "\(line)")
        #expect(try #require(number("worst", in: line)) >= 200, "\(line)")
        #expect(!IndexerLogSanitizer.redactedMessage(line).contains("REDACTED"), "the trace must survive the log sanitizer")

        // The real call answers, whichever of the two it says.
        let lines = TraceLines()
        player.reportShownPictures { lines.append($0) }
        #expect(await NativeEngineFixtures.wait(5) { !lines.all.isEmpty }, "the system never answered")
        #expect(lines.all.first?.hasPrefix("window pictures ") == true)
    }

    // MARK: Hand-over rules

    /// Sound that is decoded and waiting is not a stall. Stopping the clock
    /// for it, then restarting a tick later, cuts the sound each time.
    @Test func soundStillWaitingToBeTakenIsNotAStall() {
        // The clock reached the end of what the renderer was given.
        #expect(NativeEnginePlayer.isStarved(clock: 10, fedUntil: 10.02, sideEnded: false, waiting: 0))
        #expect(!NativeEnginePlayer.isStarved(clock: 10, fedUntil: 10.02, sideEnded: false, waiting: 40))
        // Plenty fed, the track ended, or nothing fed yet: never a stall.
        #expect(!NativeEnginePlayer.isStarved(clock: 10, fedUntil: 11, sideEnded: false, waiting: 0))
        #expect(!NativeEnginePlayer.isStarved(clock: 10, fedUntil: 10.02, sideEnded: true, waiting: 0))
        #expect(!NativeEnginePlayer.isStarved(clock: 0, fedUntil: 0, sideEnded: false, waiting: 0))
    }

    @Test func samplesBeyondFullScaleAreHeldThereAndTheRestAreUntouched() {
        var samples: [Float] = [0.25, -0.5, 1.4, -1.2, 1, -1, 0.999, 9]
        _ = NativeEngineAudioDecoder.takeLimiting()
        NativeEngineAudioDecoder.limitToFullScale(&samples, count: 7)
        // The eighth value is outside `count`.
        #expect(samples == [0.25, -0.5, 1, -1, 1, -1, 0.999, 9])
        let limiting = NativeEngineAudioDecoder.takeLimiting()
        #expect(limiting.buffers >= 1 && limiting.peak >= 1.4)
        var quiet: [Float] = [0.25, -0.5, 1, -1]
        NativeEngineAudioDecoder.limitToFullScale(&quiet, count: 4)
        #expect(quiet == [0.25, -0.5, 1, -1])
    }

    @Test func theTraceNamesHoldsLeadAndLimiting() {
        var window = NativeEngineAudioProbe.Window()
        window.buffers = 50; window.frames = 240_000; window.channels = 6; window.rate = 48_000
        window.holds = 3; window.leastLead = 0.04; window.mostLead = 1.25; window.limited = 7; window.sourcePeak = 1.31
        let line = NativeEngineAudioProbe.line(window, seconds: 5, volume: 0.35, rendererReady: true, rendererFailed: false)
        #expect(line.contains("holds=3") && line.contains("lead=0.04s to 1.25s"), "\(line)")
        #expect(line.contains("limited=7") && line.contains("loudest=1.310"), "\(line)")
        #expect(line.hasSuffix("volume=0.35"), "\(line)")
        #expect(!IndexerLogSanitizer.redactedMessage(line).contains("REDACTED"), "the trace must survive the log sanitizer")
    }

    /// The renderer is topped up before it runs short, not only when it asks.
    @Test func soundIsHandedOverWhenAskedOrWhenLessThanASecondIsAhead() {
        #expect(NativeEnginePlayer.feedsMoreSound(rendererReady: true, lead: 5))
        #expect(NativeEnginePlayer.feedsMoreSound(rendererReady: false, lead: 0.4))
        #expect(NativeEnginePlayer.feedsMoreSound(rendererReady: false, lead: -0.02))
        #expect(!NativeEnginePlayer.feedsMoreSound(rendererReady: false, lead: 1.2))
        // Nothing handed over yet (no end time): feed.
        #expect(NativeEnginePlayer.feedsMoreSound(rendererReady: false, lead: .nan))
    }

    /// During steady playback the renderer never comes close to running out
    /// of sound. Before the timed feed, the sound ahead of the clock dropped
    /// to nothing about once a second with plenty decoded and waiting.
    @MainActor @Test func theRendererNeverRunsShortOfSoundWhilePlaying() async throws {
        // Digital silence only: nothing with audible content is ever routed
        // to a player, muted or not.
        let input = try await NativeEngineFixtures.input("NativeSeekSixMinutesSilent.mkv")
        let player = NativeEnginePlayer(muted: true)
        defer { player.close() }
        await player.open(input)
        try #require(await NativeEngineFixtures.wait(15) { player.state == .playing }, "\(player.diagnostics)")
        // Let the first second of hand-over settle, then watch four seconds.
        try await Task.sleep(for: .milliseconds(800))
        var least = Double.infinity, samples = 0
        let end = ContinuousClock.now + .seconds(4)
        while ContinuousClock.now < end {
            if player.state == .playing { least = min(least, player.audioLead); samples += 1 }
            try await Task.sleep(for: .milliseconds(15))
        }
        #expect(samples > 100, "\(player.diagnostics)")
        #expect(least > 0.4, "least sound ahead of the clock: \(least) s; \(player.diagnostics)")
    }
}

private final class TraceLines: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []
    var all: [String] { lock.withLock { lines } }
    func append(_ line: String) { lock.withLock { lines.append(line) } }
}
