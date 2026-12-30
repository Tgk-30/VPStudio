import Foundation
import Testing
@testable import VPStudio

@Suite("Native Layer I Matroska", .serialized)
struct NativeMP1ConversionTests {
    @Test func validatesLayerISlotsAndKeepsItsOwn384SampleClock() throws {
        let format = NativeMPEGAudioSourceFormat.layerI
        let padded = Data([0xff, 0xff, 0x82, 0x00]) // MPEG-1 256 kb/s 44.1 kHz stereo
        let mono = Data([0xff, 0xf7, 0x84, 0xc0]) // MPEG-2 128 kb/s 24 kHz mono
        try format.validatePacket(prefix: padded, packetBytes: 280, sampleRate: 44_100, channels: 2)
        try format.validatePacket(prefix: mono, packetBytes: 256, sampleRate: 24_000, channels: 1)
        #expect(format.samplesPerFrame(at: 44_100) == 384)
        #expect(format.samplesPerFrame(at: 12_000) == nil)
        for (header, length, rate, channels) in [
            (padded, 277, 44_100, 2), (padded, 560, 44_100, 2),
            (mono, 256, 24_000, 2), (mono, 256, 48_000, 1),
            (Data([0xff, 0xf5, 0x84, 0xc0]), 256, 24_000, 1),
            (Data([0xff, 0xe7, 0x84, 0xc0]), 512, 12_000, 1),
            (Data([0xff, 0xf7, 0x04, 0xc0]), 256, 24_000, 1)
        ] as [(Data, Int, Int32, Int32)] {
            #expect(throws: NativeAudioSourceClock.Failure.self) {
                try format.validatePacket(prefix: header, packetBytes: length, sampleRate: rate, channels: channels)
            }
        }
        let delayed = NativeMatroskaCueCatalog.Track(number: 2, type: 2, codecID: "A_MPEG/L1",
            codecPrivate: Data(), codecDelayNanoseconds: 1_000_000, audioChannels: 1, audioSampleRate: 24_000)
        #expect(throws: NativeAudioSourceClock.Failure.self) {
            try format.validateMatroska(delayed, sampleRate: 24_000, channels: 1)
        }

        var initial = try NativeAudioSourceClock(kind: .mp1, sampleRate: 24_000, timestampTolerance: 25,
            codecPrivate: Data(), mpegAudioChannels: 1)
        #expect(try initial.sampleTime(prefix: mono, packetBytes: 256, approximateSample: 0) == 0)
        try initial.observe(frameSamples: 384, sampleTime: 0)
        let anchor = try #require(initial.anchor)
        var reopened = try NativeAudioSourceClock(kind: .mp1, sampleRate: 24_000, timestampTolerance: 25,
            codecPrivate: Data(), anchor: anchor, mpegAudioChannels: 1)
        #expect(try reopened.sampleTime(prefix: mono, packetBytes: 256, approximateSample: 103_693) == 103_680)
        #expect(throws: NativeAudioSourceClock.Failure.self) {
            try reopened.observe(frameSamples: 1_152, sampleTime: 103_680)
        }
    }

    @Test(arguments: ["Stereo48", "Mono24"])
    func indexedLayerIMovieRetainsThePictureAndTimedCaptionsDuringAACConversion(profile: String) async throws {
        let name = "NativeMediaMP1" + profile
        let env = ProcessInfo.processInfo.environment
        let url: URL
        if let path = env["VPSTUDIO_NATIVE_MP1_FIXTURE_ROOT"] {
            url = URL(fileURLWithPath: path).appendingPathComponent(name + ".mkv")
        } else {
            url = try #require(Bundle(for: NativeMP1FixtureBundle.self).url(forResource: name, withExtension: "mkv"))
        }
        let stereo = profile == "Stereo48"
        let channels = stereo ? 2 : 1
        let catalog = try NativeMatroskaCueCatalog.read(from: NativeMediaFileReader(url: url))
        let track = try #require(catalog.tracks.first { $0.codecID == "A_MPEG/L1" })
        #expect(track.audioChannels == channels)
        #expect(track.audioSampleRate == (stereo ? 48_000 : 24_000))
        let stream = StreamInfo(streamURL: url, quality: .unknown, codec: .h264, audio: .unknown,
            source: .unknown, hdr: .sdr, fileName: name + ".mkv", sizeBytes: nil, debridService: "local")
        #if os(visionOS)
        #expect(PlayerEngineSelector().engineOrder(for: stream, playbackMode: .apple) == [.avPlayer])
        #endif
        let owner = try NativeMediaVODSession(maximumVideoLookahead: 0, memoryHeadroom: { true },
            readerFactory: { _ in try NativeMediaFileReader(url: url) })
        defer { owner.stop() }
        _ = try await owner.start(preparingSourceTime: 4.2)
        let master = String(decoding: try await owner.resource(.master), as: UTF8.self)
        for marker in ["avc1.", "mp4a.40.2", "wvtt", "CHANNELS=\"\(channels)\"", "Original", "TIME-OFFSET=4.200000"] {
            #expect(master.contains(marker))
        }
        _ = try await owner.resource(.subtitle(track: 2, sequence: 2))
        #expect(owner.captionPresentation(track: 2, at: 4.2)?.text == "Caption remains across the seek point.")
        #expect(try #require(owner.captionPresentation(track: 2, at: 4.8)).text == nil)

        var parts: [Int: (audio: Data, video: Data)] = [:]
        for sequence in [2, 0, 3, 1] {
            parts[sequence] = try await (owner.resource(.segment(track: 1, sequence: sequence)),
                                         owner.resource(.segment(track: 0, sequence: sequence)))
        }
        var audio = try await owner.resource(.initialization(track: 1))
        var video = try await owner.resource(.initialization(track: 0))
        var end: Int64?
        for sequence in 0..<4 {
            let part = try #require(parts[sequence])
            let timing = try NativeFragmentTiming(fragment: part.audio)
            if let end { #expect(timing.decodeTime == end) }
            end = timing.decodeTime + timing.duration
            audio.append(part.audio)
            video.append(part.video)
        }
        #expect(owner.snapshot.videoEncodingAttempts == 0)
        if let path = env["VPSTUDIO_NATIVE_MP1_OUTPUT_ROOT"] {
            let output = URL(fileURLWithPath: path)
            try audio.write(to: output.appendingPathComponent(profile + ".m4a"))
            try video.write(to: output.appendingPathComponent(profile + ".mp4"))
            try Data(master.utf8).write(to: output.appendingPathComponent(profile + ".m3u8"))
        }
        await owner.shutdown()
        #expect(owner.snapshot.activeJobs == 0 && owner.snapshot.stopped)
    }
}

private final class NativeMP1FixtureBundle {}
