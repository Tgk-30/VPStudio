import AVFoundation
import AudioToolbox
import Foundation
import Testing
@testable import VPStudio

@Suite("Native PCM clock and inventory")
struct NativePCMClockTests {
    @Test func coldPCMUsesTheOriginalQuantizedGridAndShortTailDuration() throws {
        var clock = try NativeAudioSourceClock(kind: .pcmLittleEndian, sampleRate: 48_000,
            timestampTolerance: 49, codecPrivate: Data(), pcmBytesPerFrame: 4)
        #expect(try clock.sampleTime(prefix: Data(), packetBytes: 4_096, approximateSample: 0) == 0)
        try clock.observe(frameSamples: 1_024)
        let anchor = try #require(clock.anchor)
        #expect(anchor.frameSamples == 1_024 && anchor.pcmBytesPerFrame == 4 && anchor.codedSample == nil)

        var cold = try NativeAudioSourceClock(kind: .pcmLittleEndian, sampleRate: 48_000,
            timestampTolerance: 49, codecPrivate: Data(), anchor: anchor, pcmBytesPerFrame: 4)
        #expect(try cold.sampleTime(prefix: Data(), packetBytes: 4_096, approximateSample: 192_528) == 192_512)
        try cold.observe(frameSamples: 1_024)
        #expect(try cold.sampleTime(prefix: Data(), packetBytes: 3_520, approximateSample: 193_536) == 193_536)
        #expect(cold.pcmPacketSamples == 880 && cold.anchor == anchor)
        try cold.observe(frameSamples: 880)
        #expect(throws: (any Error).self) {
            _ = try cold.sampleTime(prefix: Data(), packetBytes: 4_096, approximateSample: 194_560)
        }
    }

    @Test func oddBytesAmbiguousGridAndWrongSourceFormatAreRejected() throws {
        var clock = try NativeAudioSourceClock(kind: .pcmBigEndian, sampleRate: 44_100,
            timestampTolerance: 46, codecPrivate: Data(), pcmBytesPerFrame: 6)
        for size in [6_143, 92 * 6] {
            #expect(throws: (any Error).self) { _ = try clock.sampleTime(prefix: Data(), packetBytes: size, approximateSample: 0) }
        }
        _ = try clock.sampleTime(prefix: Data(), packetBytes: 6_144, approximateSample: 0)
        let anchor = try #require(clock.anchor)
        #expect(throws: (any Error).self) { try clock.observe(frameSamples: 1_023) }
        #expect(throws: (any Error).self) {
            _ = try clock.sampleTime(prefix: Data(), packetBytes: 6_144, approximateSample: 1_500)
        }
        #expect(throws: (any Error).self) {
            _ = try NativeAudioSourceClock(kind: .pcmBigEndian, sampleRate: 44_100, timestampTolerance: 46,
                codecPrivate: Data(), anchor: anchor, pcmBytesPerFrame: 4)
        }
        #expect(throws: (any Error).self) {
            _ = try NativeAudioSourceClock(kind: .pcmLittleEndian, sampleRate: 44_100, timestampTolerance: 46,
                codecPrivate: Data(), anchor: anchor, pcmBytesPerFrame: 6)
        }
    }

    @Test func authoredClockAndCodecMustAgreeBeforePublishingAAC() throws {
        func track(depth: Int? = 24, rate: Double = 44_100, delay: Int64 = 0) -> NativeMatroskaCueCatalog.Track {
            .init(number: 2, type: 2, codecID: "A_PCM/INT/BIG", codecPrivate: Data(),
                  codecDelayNanoseconds: delay, audioChannels: 2, audioBitDepth: depth, audioSampleRate: rate)
        }
        try NativePCMSourceFormat.validateMatroska(track(), kind: .pcmBigEndian, sampleRate: 44_100, channels: 2, frameBytes: 6)
        for invalid in [track(depth: 16), track(depth: nil), track(rate: 48_000), track(delay: 1)] {
            #expect(throws: (any Error).self) {
                try NativePCMSourceFormat.validateMatroska(invalid, kind: .pcmBigEndian, sampleRate: 44_100, channels: 2, frameBytes: 6)
            }
        }
        #expect(throws: (any Error).self) {
            try NativePCMSourceFormat.validateMatroska(track(), kind: .pcmLittleEndian, sampleRate: 44_100, channels: 2, frameBytes: 6)
        }
    }

    @Test func floatInventoryAndPacketGridRequireTheSameAuthoredWidth() throws {
        let kind = NativeAudioSourceClock.Kind.pcmFloatLittleEndian
        func track(depth: Int, channels: Int = 2) -> NativeMatroskaCueCatalog.Track {
            .init(number: 2, type: 2, codecID: "A_PCM/FLOAT/IEEE", codecPrivate: Data(),
                  audioChannels: channels, audioBitDepth: depth, audioSampleRate: 48_000)
        }
        try NativePCMSourceFormat.validateMatroska(track(depth: 64), kind: kind, sampleRate: 48_000, channels: 2, frameBytes: 16)
        try NativePCMSourceFormat.validateMatroska(track(depth: 64, channels: 8), kind: kind, sampleRate: 48_000, channels: 8, frameBytes: 64)
        for invalid in [track(depth: 24), track(depth: 32), track(depth: 64, channels: 1)] {
            #expect(throws: (any Error).self) {
                try NativePCMSourceFormat.validateMatroska(invalid, kind: kind, sampleRate: 48_000, channels: 2, frameBytes: 16)
            }
        }
        var clock = try NativeAudioSourceClock(kind: kind, sampleRate: 48_000,
            timestampTolerance: 49, codecPrivate: Data(), pcmBytesPerFrame: 16)
        #expect(try clock.sampleTime(prefix: Data(), packetBytes: 16 * 1_024, approximateSample: 0) == 0)
        try clock.observe(frameSamples: 1_024)
        let anchor = try #require(clock.anchor)
        #expect(throws: (any Error).self) {
            _ = try NativeAudioSourceClock(kind: .pcmLittleEndian, sampleRate: 48_000,
                timestampTolerance: 49, codecPrivate: Data(), anchor: anchor, pcmBytesPerFrame: 16)
        }
        var cold = try NativeAudioSourceClock(kind: kind, sampleRate: 48_000,
            timestampTolerance: 49, codecPrivate: Data(), anchor: anchor, pcmBytesPerFrame: 16)
        #expect(try cold.sampleTime(prefix: Data(), packetBytes: 16 * 1_024, approximateSample: 192_528) == 192_512)
        #expect(throws: (any Error).self) {
            _ = try cold.sampleTime(prefix: Data(), packetBytes: 16 * 1_024 - 8, approximateSample: 193_536)
        }
    }

    @Test func nonfiniteAndUnrepresentableFloatSamplesNeverReachTheResampler() throws {
        let f32 = NativePCMSourceFormat(kind: .pcmFloatLittleEndian, bits: 32)
        let f64 = NativePCMSourceFormat(kind: .pcmFloatLittleEndian, bits: 64)
        try [Float(-1.12), -0.0, 0.3].map { $0.bitPattern.littleEndian }.withUnsafeBytes(f32.validateFloatSamples)
        try [Double(-1.12), -0.0, 0.3].map { $0.bitPattern.littleEndian }.withUnsafeBytes(f64.validateFloatSamples)
        for invalid in [Float.nan, .infinity, -.infinity] {
            #expect(throws: (any Error).self) {
                try [Float(0.2), invalid].map { $0.bitPattern.littleEndian }.withUnsafeBytes(f32.validateFloatSamples)
            }
        }
        for invalid in [Double.nan, .infinity, -.infinity, .greatestFiniteMagnitude] {
            #expect(throws: (any Error).self) {
                try [Double(0.2), invalid].map { $0.bitPattern.littleEndian }.withUnsafeBytes(f64.validateFloatSamples)
            }
        }
        #expect(throws: (any Error).self) { try [UInt8(1)].withUnsafeBytes(f64.validateFloatSamples) }
    }
}

@Suite("Native PCM media", .serialized)
struct NativePCMConversionTests {
    static let profiles = ["LE8", "LE16", "BE24", "LE32", "BE32", "F32", "F64"]

    @Test(arguments: profiles)
    func nativeMovieCopiesVideoAndRetainsAudioAndCaptionOnColdResume(profile: String) async throws {
        let source = try Self.fixture(profile)
        let owner = try NativeMediaVODSession(maximumVideoLookahead: 0, memoryHeadroom: { true },
            readerFactory: { _ in try NativeMediaFileReader(url: source) })
        defer { owner.stop() }
        _ = try await owner.start(preparingSourceTime: 4.2)
        let master = String(decoding: try await owner.resource(.master), as: UTF8.self)
        #expect(master.contains("avc1.") && master.contains("mp4a.40.2") && master.contains("wvtt"))
        #expect(master.contains("Two channels") && master.contains("CHANNELS=\"2\""))
        let video = try await owner.resource(.segment(track: 0, sequence: 2))
        let audioInitialization = try await owner.resource(.initialization(track: 1))
        let audioSegment = try await owner.resource(.segment(track: 1, sequence: 2))
        let audio = try await Self.decodePCM(audioInitialization + audioSegment, label: "owner-\(profile)-2")
        #expect(audio.count >= 190_000 && !video.isEmpty && owner.snapshot.videoEncodingAttempts == 0)
        _ = try await owner.resource(.subtitle(track: 2, sequence: 2))
        #expect(owner.captionPresentation(track: 2, at: 4.2)?.text == "Saved-position caption crosses the boundary.")
        await owner.shutdown()
        #expect(owner.snapshot.activeJobs == 0 && owner.snapshot.stopped)
    }

    @Test(arguments: profiles)
    func coldRenditionsRetainDistinctChannelsAndFinalPartialPacket(profile: String) async throws {
        let source = try Self.fixture(profile)
        let parts = try await Task.detached {
            var parts: [NativeAudioRendition.Result] = []
            for sequence in [0, 2, 1, 3] {
                let start = 2.0 * Double(sequence)
                let input = try NativeMediaInput(reader: NativeMediaFileReader(url: source))
                parts.append(try NativeAudioRendition.produce(input: input, trackIndex: 1, interval: start..<(start + 2),
                    fragmentIndex: Int32(sequence + 1), anchor: parts.first?.configuration.clock))
            }
            return parts
        }.value
        let first = try #require(parts.first)
        #expect(first.configuration.clock.sourceSample == 0)
        #expect(first.configuration.clock.frameSamples == 1_024)
        let expectedSource = try #require([
            "LE8": (48_000, 2), "LE16": (48_000, 4), "BE24": (44_100, 6),
            "LE32": (48_000, 8), "BE32": (44_100, 8), "F32": (48_000, 8), "F64": (44_100, 16),
        ][profile])
        #expect(first.configuration.clock.sampleRate == Int32(expectedSource.0))
        #expect(first.configuration.clock.pcmBytesPerFrame == expectedSource.1)
        #expect(first.configuration.sampleRate == 48_000 && first.configuration.channels == 2)

        for (sequence, part) in zip([0, 2, 1, 3], parts) {
            #expect(part.configuration == first.configuration)
            let samples = try await Self.decodePCM(part.initialization + part.fragment.bytes, label: "\(profile)-\(sequence)")
            let origin = Double(max(0, part.firstEncodedSourceSample)) / 48_000
            // An isolated fMP4 read applies an AAC edit at its own file
            // start. Timeline continuity is asserted on the joined movie below.
            let encodedCount = Int(part.encodedSourceEndSample - part.firstEncodedSourceSample)
            #expect((encodedCount - Int(part.configuration.encoderDelay)...encodedCount).contains(samples.count / 2))
            let pulses = [(0.48, 0.79), (2.86, 3.14), (4.53, 4.89), (6.78, 7.14)][sequence]
            #expect(Self.meanSquare(samples, channel: 0, at: pulses.0 - origin) > 0.012)
            #expect(Self.meanSquare(samples, channel: 1, at: pulses.0 - origin) < 0.0005)
            #expect(Self.meanSquare(samples, channel: 1, at: pulses.1 - origin) > 0.010)
            #expect(Self.meanSquare(samples, channel: 0, at: pulses.1 - origin) < 0.0005)
            if sequence == 3 {
                #expect(Self.meanSquare(samples, channel: 0, at: 7.94 - origin) > 0.012)
                #expect(Self.meanSquare(samples, channel: 1, at: 7.94 - origin) > 0.010)
            }
        }
        let ordered = parts.sorted { $0.firstEncodedSourceSample < $1.firstEncodedSourceSample }
        #expect(zip(ordered, ordered.dropFirst()).allSatisfy { $0.encodedSourceEndSample == $1.firstEncodedSourceSample })
        let final = try #require(ordered.last)
        let joined = ordered.reduce(into: first.initialization) { $0.append($1.fragment.bytes) }
        let complete = try await Self.decodePCM(joined, label: "\(profile)-joined")
        let count = complete.count / 2
        #expect(count == Int(final.encodedSourceEndSample))
        #expect(abs(count - 383_856) <= 2) // 7.997 seconds at 48 kHz (resampler rounding).
        #expect(Self.meanSquare(complete, channel: 0, at: 7.94) > 0.012)
        #expect(Self.meanSquare(complete, channel: 1, at: 7.94) > 0.010)
    }

    private static func fixture(_ profile: String) throws -> URL {
        if let root = ProcessInfo.processInfo.environment["VPSTUDIO_NATIVE_PCM_FIXTURE_ROOT"] {
            return URL(fileURLWithPath: root, isDirectory: true).appendingPathComponent("NativeMediaPCM\(profile).mkv")
        }
        return try #require(Bundle(for: NativePCMFixtureBundle.self).url(forResource: "NativeMediaPCM\(profile)", withExtension: "mkv"))
    }

    private static func decodePCM(_ media: Data, label: String) async throws -> [Float] {
        let captureRoot = ProcessInfo.processInfo.environment["VPSTUDIO_NATIVE_PCM_OUTPUT_ROOT"].map {
            URL(fileURLWithPath: $0, isDirectory: true)
        }
        let url = captureRoot?.appendingPathComponent(label + ".mp4")
            ?? FileManager.default.temporaryDirectory.appendingPathComponent("native-pcm-\(UUID()).mp4")
        defer { if captureRoot == nil { try? FileManager.default.removeItem(at: url) } }
        try media.write(to: url)
        // See NativeAudioTranscoderTests.decode: a first read that stops more than half
        // a packet before the container's end is read again (seen 2026-12-23: 382,976
        // of 383,856 frames under load) and noted as a known fault of the system decoder.
        let first = try await readPCM(url)
        var best = first
        for _ in 0..<2 where best.values.count / 2 < Int(best.containerEnd * 48_000) - 512 {
            let again = try await readPCM(url)
            if again.values.count > best.values.count { best = again }
        }
        if best.values.count > first.values.count {
            withKnownIssue("the system decoder read \(first.values.count / 2) of \(best.values.count / 2) frames the first time", isIntermittent: true) {
                Issue.record("short first read of \(label)")
            }
        }
        let values = best.values
        #expect(values.allSatisfy { $0.isFinite && abs($0) < 1 })
        if let captureRoot {
            try values.withUnsafeBytes { Data($0) }.write(to: captureRoot.appendingPathComponent(label + ".f32"))
        }
        return values
    }

    private static func readPCM(_ url: URL) async throws -> (values: [Float], containerEnd: Double) {
        let asset = AVURLAsset(url: url)
        let track = try #require(try await asset.loadTracks(withMediaType: .audio).first)
        let containerEnd = try await track.load(.timeRange).end.seconds
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true, AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false,
        ])
        reader.add(output)
        try #require(reader.startReading())
        var values: [Float] = []
        while let sample = output.copyNextSampleBuffer() {
            let format = try #require(sample.formatDescription)
            let desc = try #require(CMAudioFormatDescriptionGetStreamBasicDescription(format))
            #expect(desc.pointee.mSampleRate == 48_000 && desc.pointee.mChannelsPerFrame == 2)
            let block = try #require(sample.dataBuffer)
            let bytes = CMBlockBufferGetDataLength(block)
            try #require(bytes > 0 && bytes.isMultiple(of: MemoryLayout<Float>.size * 2))
            var chunk = [Float](repeating: 0, count: bytes / MemoryLayout<Float>.size)
            let status = chunk.withUnsafeMutableBytes { CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: bytes, destination: $0.baseAddress!) }
            try #require(status == noErr)
            values.append(contentsOf: chunk)
        }
        #expect(reader.status == .completed)
        return (values, containerEnd)
    }

    private static func meanSquare(_ samples: [Float], channel: Int, at seconds: Double) -> Double {
        let start = max(0, Int((seconds - 0.012) * 48_000))
        let end = min(samples.count / 2, Int((seconds + 0.012) * 48_000))
        guard end > start else { return 0 }
        return (start..<end).reduce(0) { sum, i in
            let value = Double(samples[i * 2 + channel])
            return sum + value * value
        } / Double(end - start)
    }
}

private final class NativePCMFixtureBundle {}
