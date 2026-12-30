import AVFoundation
import AudioToolbox
import Foundation
import Testing
@testable import VPStudio

@Suite("Native MP3 sample grid")
struct NativeMP3ClockTests {
    @Test func validatesPaddedVariableBitrateFramesAndReusesTheOriginOnIndependentReads() throws {
        let normal = Data([0xff, 0xfb, 0x90, 0x00]) // 128 kb/s at 44.1 kHz
        let padded = Data([0xff, 0xfb, 0xa2, 0x00]) // 160 kb/s plus one padding byte
        var first = try NativeAudioSourceClock(kind: .mp3, sampleRate: 44_100, timestampTolerance: 46,
            codecPrivate: Data(), mpegAudioChannels: 2)
        #expect(try first.sampleTime(prefix: normal, packetBytes: 417, approximateSample: 0) == 0)
        try first.observe(frameSamples: 1_152)
        #expect(try first.sampleTime(prefix: padded, packetBytes: 523, approximateSample: 1_147) == 1_152)
        let anchor = try #require(first.anchor)
        #expect(anchor.frameSamples == 1_152 && anchor.codedSample == nil)
        var cold = try NativeAudioSourceClock(kind: .mp3, sampleRate: 44_100, timestampTolerance: 46,
            codecPrivate: Data(), anchor: anchor, mpegAudioChannels: 2)
        #expect(try cold.sampleTime(prefix: normal, packetBytes: 417, approximateSample: 177_419) == 177_408)
        #expect(cold.anchor == anchor)
        #expect(throws: NativeAudioSourceClock.Failure.self) { try cold.observe(frameSamples: 576) }
    }

    @Test func invalidRawHeadersAndFalseAuthoredMetadataNeverValidate() throws {
        for (header, length) in [
            ([0xff, 0xf3, 0x90, 0x00], 417), // MPEG-2 header in an MPEG-1 track
            ([0xff, 0xfb, 0x90, 0xc0], 417), // mono in a stereo track
            ([0xff, 0xfb, 0x94, 0x00], 384), // different sampling frequency
            ([0xff, 0xfb, 0x00, 0x00], 417), // free format (no validated size)
            ([0xff, 0xfb, 0x90, 0x00], 834), // concatenated frames
            ([0xff, 0xfb, 0x90, 0x00], 416)  // truncated packet
        ] as [([UInt8], Int)] {
            #expect(throws: NativeAudioSourceClock.Failure.self) {
                try NativeMPEGAudioSourceFormat.layerIII.validatePacket(prefix: Data(header), packetBytes: length, sampleRate: 44_100, channels: 2)
            }
        }
        for track in [
            NativeMatroskaCueCatalog.Track(number: 2, type: 2, codecID: "A_MPEG/L2", codecPrivate: Data(),
                audioChannels: 2, audioSampleRate: 44_100),
            NativeMatroskaCueCatalog.Track(number: 2, type: 2, codecID: "A_MPEG/L3", codecPrivate: Data([1]),
                audioChannels: 2, audioSampleRate: 44_100),
            NativeMatroskaCueCatalog.Track(number: 2, type: 2, codecID: "A_MPEG/L3", codecPrivate: Data(),
                codecDelayNanoseconds: 1, audioChannels: 2, audioSampleRate: 44_100)
        ] {
            #expect(throws: NativeAudioSourceClock.Failure.self) {
                try NativeMPEGAudioSourceFormat.layerIII.validateMatroska(track, sampleRate: 44_100, channels: 2)
            }
        }
    }

    @Test(arguments: [22_050, 24_000, 16_000, 11_025, 12_000, 8_000] as [Int32])
    func lowSamplingFrequencyFramesUse576SamplesAcrossColdReads(rate: Int32) throws {
        let baseRates: [Int32] = [44_100, 48_000, 32_000]
        let divisor: Int32 = rate >= 16_000 ? 2 : 4
        let frequency = try #require(baseRates.firstIndex(of: rate * divisor))
        let version: UInt8 = divisor == 2 ? 0xf3 : 0xe3
        let bits = 0x40 | UInt8(frequency << 2) // 32 kb/s
        let header = Data([0xff, version, bits, 0xc0])
        let padded = Data([0xff, version, bits | 2, 0xc0])
        let bytes = 72_000 * 32 / Int(rate)
        var origin = try NativeAudioSourceClock(kind: .mp3, sampleRate: rate, timestampTolerance: 26,
            codecPrivate: Data(), mpegAudioChannels: 1)
        #expect(try origin.sampleTime(prefix: header, packetBytes: bytes, approximateSample: 0) == 0)
        try origin.observe(frameSamples: 576)
        let anchor = try #require(origin.anchor)
        #expect(anchor.frameSamples == 576)
        var cold = try NativeAudioSourceClock(kind: .mp3, sampleRate: rate, timestampTolerance: 26,
            codecPrivate: Data(), anchor: anchor, mpegAudioChannels: 1)
        #expect(try cold.sampleTime(prefix: padded, packetBytes: bytes + 1, approximateSample: 173_388) == 173_376)
        try cold.observe(frameSamples: 576)
        #expect(throws: NativeAudioSourceClock.Failure.self) { try cold.observe(frameSamples: 1_152) }
        #expect(throws: NativeAudioSourceClock.Failure.self) {
            _ = try cold.sampleTime(prefix: header, packetBytes: bytes * 2, approximateSample: 174_000)
        }
        #expect(throws: NativeAudioSourceClock.Failure.self) {
            _ = try cold.sampleTime(prefix: Data([0xff, 0xeb, bits, 0xc0]), packetBytes: bytes, approximateSample: 174_000)
        }
        var mismatched = anchor
        mismatched.frameSamples = 1_152
        #expect(throws: NativeAudioSourceClock.Failure.self) {
            _ = try NativeAudioSourceClock(kind: .mp3, sampleRate: rate, timestampTolerance: 26,
                codecPrivate: Data(), anchor: mismatched, mpegAudioChannels: 1)
        }
    }
}

@Suite("Native MP3 media", .serialized)
struct NativeMP3ConversionTests {
    @Test(arguments: ["Stereo44", "Mono48"])
    func coldIndexedMoviePublishesAVCAACAndCaptionsWithoutReencodingVideo(profile: String) async throws {
        try await verifyColdIndexedMovie(profile: profile, sourceRate: profile == "Stereo44" ? 44_100 : 48_000)
    }

    @Test(arguments: ["LowRate", "VeryLowRate"])
    func lowRateScenePreparesWithItsTrueSampleGrid(profile: String) async throws {
        try await verifyColdIndexedMovie(profile: profile, sourceRate: profile == "LowRate" ? 24_000 : 12_000)
    }

    private func verifyColdIndexedMovie(profile: String, sourceRate: Int) async throws {
        let source = try Self.fixture(profile)
        let expectedChannels = profile == "Stereo44" ? 2 : 1
        let catalog = try NativeMatroskaCueCatalog.read(from: NativeMediaFileReader(url: source))
        #expect(catalog.tracks[1].codecID == "A_MPEG/L3" && catalog.tracks[1].audioChannels == expectedChannels)
        #expect(catalog.tracks[1].audioSampleRate == Double(sourceRate))
        let owner = try NativeMediaVODSession(maximumVideoLookahead: 0, memoryHeadroom: { true },
            readerFactory: { _ in try NativeMediaFileReader(url: source) })
        defer { owner.stop() }
        _ = try await owner.start(preparingSourceTime: 4.2)
        let master = String(decoding: try await owner.resource(.master), as: UTF8.self)
        for marker in ["avc1.", "mp4a.40.2", "wvtt", "CHANNELS=\"\(expectedChannels)\"", "Original"] {
            #expect(master.contains(marker))
        }
        _ = try await owner.resource(.subtitle(track: 2, sequence: 2))
        #expect(owner.captionPresentation(track: 2, at: 4.2)?.text == "Saved-position caption crosses the boundary.")
        let gap = try #require(owner.captionPresentation(track: 2, at: 4.7))
        #expect(gap.text == nil && gap.content == nil)

        var segments: [Int: (audio: Data, video: Data)] = [:]
        for sequence in [2, 0, 3, 1] {
            segments[sequence] = try await (owner.resource(.segment(track: 1, sequence: sequence)),
                                            owner.resource(.segment(track: 0, sequence: sequence)))
        }
        var audio = try await owner.resource(.initialization(track: 1))
        var video = try await owner.resource(.initialization(track: 0))
        var lastEnd: Int64?
        for sequence in 0..<4 {
            let part = try #require(segments[sequence])
            let timing = try NativeFragmentTiming(fragment: part.audio)
            if let lastEnd { #expect(timing.decodeTime == lastEnd) }
            lastEnd = timing.decodeTime + timing.duration
            audio.append(part.audio)
            video.append(part.video)
        }
        #expect(owner.snapshot.videoEncodingAttempts == 0)
        let capture = ProcessInfo.processInfo.environment["VPSTUDIO_NATIVE_MP3_OUTPUT_ROOT"]
        let dir = capture.map { URL(fileURLWithPath: $0, isDirectory: true) } ?? FileManager.default.temporaryDirectory
        let output = dir.appendingPathComponent(capture == nil ? "vpstudio-mp3-\(UUID()).m4a" : "\(profile)-joined.m4a")
        defer { if capture == nil { try? FileManager.default.removeItem(at: output) } }
        try audio.write(to: output)
        if capture != nil { try video.write(to: dir.appendingPathComponent("\(profile)-video.mp4")) }
        let deliveryRate = sourceRate == 44_100 ? 48_000 : sourceRate
        let referenceSamples = ["Stereo44": 386_195, "Mono48": 385_920, "LowRate": 193_536, "VeryLowRate": 96_192]
        let sampleCount = try #require(referenceSamples[profile])
        let pcm = try await Self.decode(output, sampleRate: deliveryRate)
        #expect(pcm.channels == expectedChannels)
        #expect(abs(pcm.frames - sampleCount) <= 1_024) // At most one delivery frame of padding.
        #expect(pcm.maximum > 0.18 && pcm.maximum < 0.85)
        await owner.shutdown()
        #expect(owner.snapshot.activeJobs == 0 && owner.snapshot.stopped)
    }

    private static func fixture(_ profile: String) throws -> URL {
        if let root = ProcessInfo.processInfo.environment["VPSTUDIO_NATIVE_MP3_FIXTURE_ROOT"] {
            return URL(fileURLWithPath: root, isDirectory: true).appendingPathComponent("NativeMediaMP3\(profile).mkv")
        }
        return try #require(Bundle(for: NativeMP3FixtureBundle.self)
            .url(forResource: "NativeMediaMP3\(profile)", withExtension: "mkv"))
    }

    private static func decode(_ url: URL, sampleRate: Int) async throws -> (channels: Int, frames: Int, maximum: Float) {
        let asset = AVURLAsset(url: url)
        let track = try #require(try await asset.loadTracks(withMediaType: .audio).first)
        let format = try #require(try await track.load(.formatDescriptions).first)
        let clock = try #require(CMAudioFormatDescriptionGetStreamBasicDescription(format)).pointee
        #expect(clock.mSampleRate == Double(sampleRate))
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true, AVLinearPCMIsNonInterleaved: false,
        ])
        reader.add(output)
        try #require(reader.startReading())
        var frames = 0
        var maximum: Float = 0
        while let buffer = output.copyNextSampleBuffer() {
            frames += CMSampleBufferGetNumSamples(buffer)
            let block = try #require(CMSampleBufferGetDataBuffer(buffer))
            var pointer: UnsafeMutablePointer<Int8>?
            var length = 0
            try #require(CMBlockBufferGetDataPointer(block, atOffset: 0, lengthAtOffsetOut: nil,
                totalLengthOut: &length, dataPointerOut: &pointer) == kCMBlockBufferNoErr)
            let data = try #require(pointer)
            let count = length / MemoryLayout<Float>.stride
            try #require(count > 0)
            let values = UnsafeRawPointer(data).assumingMemoryBound(to: Float.self)
            for index in 0..<count { maximum = max(maximum, abs(values[index])) }
        }
        #expect(reader.status == .completed)
        return (Int(clock.mChannelsPerFrame), frames, maximum)
    }
}

private final class NativeMP3FixtureBundle {}
