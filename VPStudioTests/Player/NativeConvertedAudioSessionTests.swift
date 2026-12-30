import Foundation
import AVFoundation
import CoreVideo
import Testing
@testable import VPStudio

@Suite("Native converted audio movie session", .serialized)
struct NativeConvertedAudioSessionTests {
    static let resources = ["NativeMediaMixedDTSClock", "NativeMediaMixedAudioClock"]

    @Test func cancellationDuringConvertedAudioBootstrapWakesItsActualInput() async throws {
        let fixture = try Self.fixture()
        defer { fixture.server.stop(); fixture.session.stop() }
        let factory = ConvertedAudioReaderFactory(stream: fixture.stream)
        let session = try NativeMediaVODSession { pin in try factory.reader(pin: pin) }
        let task = Task { try await session.start(preparingSourceTime: 44.75) }
        let reached = await Task.detached { factory.blocked.entered.wait(timeout: .now() + 10) == .success }.value
        guard reached else {
            task.cancel(); factory.blocked.cancel(); await session.shutdown()
            Issue.record("Converted audio source worker never entered its bounded read gate")
            return
        }
        let start = ContinuousClock.now
        task.cancel()
        if case .success = await task.result { Issue.record("Cancelled conversion published an endpoint") }
        await session.shutdown()
        #expect(factory.blocked.wasCancelled)
        #expect(ContinuousClock.now - start < .seconds(3))
        #expect(session.snapshot.stopped && session.snapshot.activeJobs == 0 && session.snapshot.sourceCacheBytes == 0)
    }

    /// A converted 7.1 bed is served as AAC 5.1 (8 channels play silent on
    /// Apple Vision Pro), while the track picker still reports the source.
    @Test func aSevenOneTrackIsServedAsFiveOneButNamedForItsSource() async throws {
        let fixture = try Self.fixture("NativeMedia71Silent")
        defer { fixture.server.stop(); fixture.session.stop() }
        _ = try await fixture.session.start(preparingSourceTime: 0)
        let master = String(decoding: try await fixture.session.resource(.master), as: UTF8.self)
        #expect(master.contains("AUDIO-aac") && master.contains("CHANNELS=\"6\"") && !master.contains("CHANNELS=\"8\""), "\(master)")
        let names = fixture.session.audioRenditionNames
        #expect(names.count == 1)
        #expect(names.compactMap { fixture.session.authoredAudio(rendition: $0)?.channels } == [8])
        let header = try await fixture.session.resource(.initialization(track: 1))
        let bytes = try await fixture.session.resource(.segment(track: 1, sequence: 0))
        let pcm = try await NativeAudioTranscoderTests.decode(header + bytes)
        #expect(pcm.channels == 6 && pcm.rate == 48_000 && pcm.frames > 0)
        await fixture.session.shutdown()
    }

    @Test(arguments: resources)
    func sourceSessionRetainsAllTracksAndColdGeneratesConvertedAudioAtTheMovieClock(resource: String) async throws {
        let fixture = try Self.fixture(resource)
        defer { fixture.server.stop(); fixture.session.stop() }
        _ = try await fixture.session.start(preparingSourceTime: 44.75)
        let master = try await fixture.session.resource(.master)
        let text = try #require(String(data: master, encoding: .utf8))
        #expect(text.contains("AUDIO-aac") && text.contains("CHANNELS=\"6\""))
        let mixed = resource == "NativeMediaMixedAudioClock"
        let subtitleStart = mixed ? 5 : 2
        #expect(text.contains("t\(subtitleStart)/index.m3u8") && text.contains("t\(subtitleStart + 1)/index.m3u8"))
        let tracks: [(index: Int32, rate: Double, channels: Int)] = mixed
            ? [(1, 48_000, 1), (2, 48_000, 6), (3, 48_000, 6), (4, 96_000, 2)] : [(1, 48_000, 6)]
        for sequence in [0, 22, 6, 37, 1] {
            for track in tracks {
                let bytes = try await fixture.session.resource(.segment(track: track.index, sequence: sequence))
                let clock = try NativeFragmentTiming(fragment: bytes)
                #expect(clock.sequenceNumber == UInt32(sequence + 1))
                #expect(clock.sampleCount > 1 && clock.duration > 0)
                let start = Double(clock.decodeTime) / track.rate
                #expect(start >= Double(sequence * 2) && start < Double(sequence * 2) + 0.15)
                let header = try await fixture.session.resource(.initialization(track: track.index))
                let pcm = try await NativeAudioTranscoderTests.decode(header + bytes)
                #expect(pcm.channels == track.channels && pcm.rate == track.rate)
                // A packet-copied AAC track starts on the movie's source-global
                // clock through an authored empty edit (converted tracks carry
                // the same offset in tfdt). Decoding init + first segment on
                // its own renders that edit as leading silence; it is not part
                // of the segment's sound.
                let lead = sequence == 0 ? try Self.leadingEmptyEdit(in: header) : 0
                #expect(lead >= 0 && start + lead < Double(sequence * 2) + 0.15, "track \(track.index) starts at \(start + lead)")
                #expect(abs(Double(pcm.frames) / pcm.rate - lead - 2) < 0.06,
                        "track \(track.index) sequence \(sequence): \(pcm.frames) frames, leading empty edit \(lead) s")
                #expect(pcm.energy.allSatisfy { $0 > 0.1 })
                if mixed, track.index > 1 {
                    // Native AAC's decoded six-channel order is center-first,
                    // as the independent short-fixture channel test verifies.
                    let bases = track.index == 2 ? [440, 220, 330, 550, 660, 55]
                        : track.index == 3 ? [445, 225, 335, 555, 665, 55] : [275, 575]
                    for channel in 0..<pcm.channels {
                        let frequency = bases[channel] + (pcm.channels == 6 && channel == 5 ? 0 : sequence * 6)
                        let signal = NativeAudioTranscoderTests.power(pcm.prefix, channels: pcm.channels, channel: channel, rate: pcm.rate, frequency: frequency)
                        let wrong = NativeAudioTranscoderTests.power(pcm.prefix, channels: pcm.channels, channel: channel, rate: pcm.rate, frequency: frequency + 19)
                        #expect(signal > 100 * wrong, "Every native channel must carry this source interval's actual tone, not only a matching tfdt")
                        print("NATIVE_CONVERTED_AUDIO_TONE track=\(track.index) sequence=\(sequence) channel=\(channel) expected=\(frequency) power=\(signal) control=\(wrong)")
                    }
                }
                print("NATIVE_CONVERTED_AUDIO_SEGMENT source=\(resource) track=\(track.index) sequence=\(sequence) decodeStart=\(start) samples=\(clock.sampleCount) nativeFrames=\(pcm.frames) channels=\(pcm.channels) bytes=\(bytes.count)")
            }
        }
        await fixture.session.shutdown()
        #expect(fixture.session.snapshot.stopped && fixture.session.snapshot.activeJobs == 0 && fixture.session.snapshot.cacheBytes == 0)
    }

    #if os(visionOS)
    @MainActor @Test(arguments: resources)
    func nativeExpandedMovieKeepsOriginalPicturesAcrossConvertedAudioSeeks(resource: String) async throws {
        let fixture = try Self.fixture(resource)
        defer { fixture.server.stop(); fixture.session.stop() }
        #expect(NativeMediaVODSession.canAttempt(fixture.stream))
        let prepared = try await AVPlayerEngine(resolveStream: { $0 }).prepare(stream: fixture.stream, remuxMatroska: true, sourceTime: 44.75,
            makePlayer: silentFixturePlayer)
        let player = try #require(prepared.avPlayer)
        let item = try #require(player.currentItem as? NativeMediaVODPlayerItem)
        player.isMuted = true
        let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange])
        item.add(output)
        defer { player.pause(); player.replaceCurrentItem(with: nil); item.remove(output) }
        try await AVPlayerEngine.waitUntilItemReady(player: player, timeout: 18)
        let audio = try #require(try await item.asset.loadMediaSelectionGroup(for: .audible))
        let subtitles = try #require(try await item.asset.loadMediaSelectionGroup(for: .legible))
        let mixed = resource == "NativeMediaMixedAudioClock"
        #expect(audio.options.count == (mixed ? 4 : 1) && subtitles.options.count == 2)
        if mixed {
            #expect(Set(audio.options.compactMap(\.extendedLanguageTag)) == ["en", "fr", "ja", "de"])
            item.select(try #require(audio.options.first { $0.extendedLanguageTag == "ja" }), in: audio)
        }
        player.play()
        try await AVPlayerEngine.waitUntilReady(player: player, isMountedSurfaceReady: { true }, timeout: 18, onState: { _, _ in })
        try #require(await player.seek(to: CMTime(seconds: 44.75, preferredTimescale: 1_000), toleranceBefore: .zero, toleranceAfter: .zero))
        let before = try await NativeMediaLoopbackServerTests().nativePicture(player: player, output: output, after: 44.74)
        let referenceResources = try await Task.detached {
            try NativeMediaLoopbackServerTests.remuxedFixtureResources(resource: "NativeMediaClosedHEVCAC3Clock")
        }.value
        let reference = try await NativeMediaLoopbackServerTests.referenceFrames(referenceResources.resources,
            timeRange: CMTimeRange(start: CMTime(seconds: 43, preferredTimescale: 1), duration: CMTime(seconds: 3, preferredTimescale: 1)),
            pixelFormat: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange)
        #expect(reference.contains { $0.hash == before.hash })
        let host = try VODNativePresentationHost(player: player, subtitles: subtitles, usesAppPresentation: true)
        do {
            try #require(await host.expand(player: player))
            let start = player.currentTime().seconds
            let deadline = ContinuousClock.now + .seconds(45)
            var changes = 0
            let languages = ["de", "fr", "en", "ja"]
            while player.currentTime().seconds < start + 30 {
                try #require(ContinuousClock.now < deadline)
                let time = player.currentTime()
                if output.hasNewPixelBuffer(forItemTime: time) { _ = output.copyPixelBuffer(forItemTime: time, itemTimeForDisplay: nil) }
                if mixed, changes < languages.count, time.seconds >= start + Double((changes + 1) * 7) {
                    let option = try #require(audio.options.first { $0.extendedLanguageTag == languages[changes] })
                    item.select(option, in: audio)
                    print("NATIVE_CONVERTED_AUDIO_LANGUAGE selected=\(languages[changes]) time=\(time.seconds)")
                    changes += 1
                }
                try await Task.sleep(for: .milliseconds(50))
            }
            player.pause()
            let seek = AVPlayerSeekRequest(player: player, to: 44.75, refreshesPausedRendering: true)
            try #require(await seek.wait() == .completed)
            let expanded = try await NativeMediaLoopbackServerTests().nativePicture(player: player, output: output, after: 44.74)
            #expect(reference.contains { $0.hash == expanded.hash })
            await host.collapse()
            let returned = try await NativeMediaLoopbackServerTests().nativePicture(player: player, output: output, after: 44.74)
            #expect(reference.contains { $0.hash == returned.hash })
            #expect(player.rate == 0 && player.currentItem === item)
            if mixed {
                #expect(changes == languages.count)
                #expect(item.currentMediaSelection.selectedMediaOption(in: audio)?.extendedLanguageTag == "ja")
            }
            print("NATIVE_CONVERTED_AUDIO_EXPANDED source=\(resource) sustained=30 before=\(before.time) expanded=\(expanded.time) returned=\(returned.time) paused=true audio=\(audio.options.count) subtitles=\(subtitles.options.count)")
            await host.close()
        } catch { await host.close(); await AVPlayerEngine.discardPreparedSession(prepared); throw error }
        await AVPlayerEngine.discardPreparedSession(prepared)
    }
    #endif

    /// Seconds of a leading empty edit (media_time -1) in an fMP4 init, or 0.
    static func leadingEmptyEdit(in initialization: Data) throws -> Double {
        let bytes = [UInt8](initialization)
        func payload(_ type: String) -> Int? {
            let tag = Array(type.utf8)
            guard bytes.count >= 8 else { return nil }
            return (4...(bytes.count - 4)).first { Array(bytes[$0..<($0 + 4)]) == tag }.map { $0 + 4 }
        }
        func u32(_ at: Int) -> UInt32 { bytes[at..<(at + 4)].reduce(0) { $0 << 8 | UInt32($1) } }
        guard let edits = payload("elst") else { return 0 }
        let movie = try #require(payload("mvhd"))
        try #require(bytes[movie] == 0 && bytes[edits] == 0, "version 0 mvhd and elst")
        let timescale = Double(u32(movie + 12))
        guard u32(edits + 4) > 0, u32(edits + 12) == UInt32.max else { return 0 }
        return Double(u32(edits + 8)) / timescale
    }

    private static func fixture(_ resource: String = "NativeMediaMixedDTSClock") throws -> (server: NativeMediaRangeFixtureServer, session: NativeMediaVODSession, stream: StreamInfo) {
        let file = try #require(Bundle(for: ConvertedAudioBundle.self).url(forResource: resource, withExtension: "mkv"))
        let server = try NativeMediaRangeFixtureServer(media: Data(contentsOf: file))
        do {
            let url = try server.start()
            let stream = Fixtures.stream(url: url.absoluteString, codec: .h265, audio: resource == "NativeMediaMixedDTSClock" ? .dts : .trueHD,
                fileName: resource + ".mkv").markingTrustedConfiguredServerURL()
            return (server, try NativeMediaVODSession(stream: stream), stream)
        } catch { server.stop(); throw error }
    }
}

private final class ConvertedAudioBundle {}

private final class ConvertedAudioReaderFactory: @unchecked Sendable {
    let blocked = ConvertedAudioReadGate()
    private let stream: StreamInfo
    private let lock = NSLock()
    private var calls = 0
    init(stream: StreamInfo) { self.stream = stream }
    func reader(pin: NativeMediaHTTPRangeReader.RepresentationPin) throws -> any NativeMediaByteReader {
        let ordinal = lock.withLock { calls += 1; return calls }
        let reader = try NativeMediaHTTPRangeReader(stream: stream, representationPin: pin)
        return ordinal == 2 ? BlockedConvertedAudioReader(base: reader, gate: blocked) : reader
    }
}

private final class ConvertedAudioReadGate: @unchecked Sendable {
    let entered = DispatchSemaphore(value: 0)
    private let condition = NSCondition()
    private var cancelled = false
    var wasCancelled: Bool { condition.lock(); defer { condition.unlock() }; return cancelled }
    func wait() throws {
        condition.lock()
        defer { condition.unlock() }
        entered.signal()
        let deadline = Date().addingTimeInterval(8)
        while !cancelled, condition.wait(until: deadline) {}
        throw NativeMediaHTTPRangeReader.Failure.cancelled
    }
    func cancel() { condition.lock(); cancelled = true; condition.broadcast(); condition.unlock() }
}

private final class BlockedConvertedAudioReader: NativeMediaByteReader, @unchecked Sendable {
    private let base: NativeMediaHTTPRangeReader
    private let gate: ConvertedAudioReadGate
    init(base: NativeMediaHTTPRangeReader, gate: ConvertedAudioReadGate) { self.base = base; self.gate = gate }
    func read(into buffer: UnsafeMutablePointer<UInt8>, count: Int) throws -> Int { try gate.wait(); return try base.read(into: buffer, count: count) }
    func seek(to offset: Int64, relativeTo origin: Int32) throws -> Int64 { try base.seek(to: offset, relativeTo: origin) }
    func size() throws -> Int64 { try base.size() }
    func cancel() { gate.cancel(); base.cancel() }
}
