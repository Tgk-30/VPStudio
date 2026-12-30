import AVFoundation
import AudioToolbox
import Foundation
import Testing
@testable import VPStudio

@Suite("Native Opus source configuration and timing")
struct NativeOpusPolicyTests {
    static let stereo = Data([79, 112, 117, 115, 72, 101, 97, 100, 1, 2, 56, 1, 128, 187, 0, 0, 0, 0, 0])

    @Test func headerRetainsDelayGainAndAuthoredChannelMapping() throws {
        let stereo = try NativeOpusConfiguration(Self.stereo)
        #expect(stereo.channels == 2 && stereo.preSkip == 312 && stereo.outputGain == 0)
        var surround = Self.stereo
        surround[9] = 6; surround[16] = 0; surround[17] = 6; surround[18] = 1
        surround.append(contentsOf: [4, 2, 0, 4, 1, 2, 3, 5])
        let parsed = try NativeOpusConfiguration(surround)
        #expect(parsed.channels == 6 && parsed.mappingFamily == 1 && parsed.outputGain == 1_536)
        try parsed.validateMatroska(delayNanoseconds: 6_500_000, prerollNanoseconds: 80_000_000, channels: 6)
        surround[16] = 0; surround[17] = 250
        #expect(try NativeOpusConfiguration(surround).outputGain == -1_536)
    }

    @Test func malformedUnsupportedAndMismatchedConfigurationsFailClosed() throws {
        for length in [0, 8, 18, 20, 277] {
            let value = Data(Self.stereo.prefix(length)) + Data(repeating: 0, count: max(0, length - Self.stereo.count))
            #expect(throws: (any Error).self) { try NativeOpusConfiguration(value) }
        }
        for (index, value): (Int, UInt8) in [(0, 0), (8, 2), (9, 0), (9, 9), (18, 2)] {
            var data = Self.stereo; data[index] = value
            #expect(throws: (any Error).self) { try NativeOpusConfiguration(data) }
        }
        var map = Self.stereo; map[9] = 6; map[18] = 1
        map.append(contentsOf: [4, 2, 0, 4, 1, 2, 3, 6])
        #expect(throws: (any Error).self) { try NativeOpusConfiguration(map) }
        map[26] = 5; map[19] = 0
        #expect(throws: (any Error).self) { try NativeOpusConfiguration(map) }
        let parsed = try NativeOpusConfiguration(Self.stereo)
        for delay: Int64 in [-1, 0, 6_500_003, Int64.max] {
            #expect(throws: (any Error).self) { try parsed.validateMatroska(delayNanoseconds: delay, prerollNanoseconds: 80_000_000, channels: 2) }
        }
        for preroll: Int64 in [-1, 2_000_000_001, Int64.max] {
            #expect(throws: (any Error).self) { try parsed.validateMatroska(delayNanoseconds: 6_500_000, prerollNanoseconds: preroll, channels: 2) }
        }
        #expect(throws: (any Error).self) { try parsed.validateMatroska(delayNanoseconds: 6_500_000, prerollNanoseconds: 80_000_000, channels: 1) }
    }

    @Test func packetTOCRetainsFractionalMillisecondAndVariableDurations() throws {
        for (toc, samples): (UInt8, Int64) in [(128, 120), (136, 240), (144, 480), (152, 960), (16, 1_920), (24, 2_880), (25, 5_760), (96, 480), (104, 960)] {
            #expect(try NativeOpusConfiguration.packetSamples(prefix: Data([toc]), packetBytes: 20) == samples)
        }
        #expect(try NativeOpusConfiguration.packetSamples(prefix: Data([131, 48]), packetBytes: 100) == 5_760)
        for bytes in [Data(), Data([131]), Data([131, 0]), Data([131, 49]), Data([27, 3])] {
            #expect(throws: (any Error).self) { try NativeOpusConfiguration.packetSamples(prefix: bytes, packetBytes: 100) }
        }
        #expect(throws: (any Error).self) { try NativeOpusConfiguration.packetSamples(prefix: Data([128, 0]), packetBytes: 1) }
        #expect(throws: (any Error).self) { try NativeOpusConfiguration.packetSamples(prefix: Data([128]), packetBytes: 16 * 1_024 * 1_024 + 1) }
    }

    @Test func sourceClockPreservesPreskipAndColdVariablePacketGrid() throws {
        var clock = try NativeAudioSourceClock(kind: .opus, sampleRate: 48_000, timestampTolerance: 49,
            codecPrivate: Self.stereo, initialPacketCorrection: 24)
        #expect(try clock.sampleTime(prefix: Data([152]), packetBytes: 100, approximateSample: -336) == -312)
        let anchor = try #require(clock.anchor)
        #expect(anchor.codedSample == 312 && anchor.frameSamples == 120)
        for sample: Int64 in [648, 1_608, 4_488, 191_688, 287_688, 172_800_048] {
            var cold = try NativeAudioSourceClock(kind: .opus, sampleRate: 48_000, timestampTolerance: 49,
                codecPrivate: Self.stereo, anchor: anchor, initialPacketCorrection: 24)
            let coarse = Int64((Double(sample) / 48).rounded()) * 48
            #expect(try cold.sampleTime(prefix: Data([128]), packetBytes: 20, approximateSample: coarse) == sample)
        }
        #expect(throws: (any Error).self) { try clock.sampleTime(prefix: Data([128]), packetBytes: 20, approximateSample: 108) }
        for tolerance: Int64 in [60, 97] {
            #expect(throws: (any Error).self) { try NativeAudioSourceClock(kind: .opus, sampleRate: 48_000, timestampTolerance: tolerance, codecPrivate: Self.stereo) }
        }
        #expect(throws: (any Error).self) { try NativeAudioSourceClock(kind: .opus, sampleRate: 44_100, timestampTolerance: 45, codecPrivate: Self.stereo) }
        let bad = NativeAudioSourceClock.Anchor(kind: .opus, sampleRate: 48_000, sourceSample: -312, codedSample: 120, frameSamples: 120)
        #expect(throws: (any Error).self) { try NativeAudioSourceClock(kind: .opus, sampleRate: 48_000, timestampTolerance: 49, codecPrivate: Self.stereo, anchor: bad) }
    }
}

@Suite("Actual native Opus renditions", .serialized)
struct NativeOpusConversionTests {
    static let kinds = ["Stereo20", "Stereo2p5", "Stereo60", "Surround20", "Gain6dB", "AV1Stereo20"]

    @Test(arguments: kinds)
    func coldRenditionsJoinOnTheSameSampleGridAndDecodeNatively(kind: String) async throws {
        let parts = try await Task.detached {
            var results: [NativeAudioRendition.Result] = []
            for second in stride(from: 0, to: 8, by: 2) {
                let input = try NativeMediaInput(reader: NativeMediaFileReader(url: Self.fixture(kind)))
                let result = try NativeAudioRendition.produce(input: input, trackIndex: 1,
                    interval: Double(second)..<Double(second + 2), fragmentIndex: Int32(second / 2 + 1), anchor: results.first?.configuration.clock)
                results.append(result)
            }
            return results
        }.value
        let first = try #require(parts.first)
        #expect(first.configuration.sampleRate == 48_000)
        #expect(first.configuration.channels == (kind == "Surround20" ? 6 : 2))
        #expect(first.configuration.clock.kind == .opus && first.configuration.clock.frameSamples == 120)
        #expect(first.configuration.clock.sourceSample == (kind == "Stereo2p5" ? -120 : -312))
        for (index, part) in parts.enumerated() {
            #expect(part.configuration == first.configuration && part.initialization == first.initialization)
            #expect(part.fragment.timing.sequenceNumber == UInt32(index + 1))
            if index > 0 { #expect(parts[index - 1].encodedSourceEndSample == part.firstEncodedSourceSample) }
        }
        let joined = first.initialization + parts.reduce(into: Data()) { $0.append($1.fragment.bytes) }
        let original = try await Self.decode(joined)
        #expect(original.rate == 48_000 && original.channels == Int(first.configuration.channels))
        #expect(abs(original.firstTime) <= 1 / original.rate)
        // The join is complete when the container ends at 8 s. A decoder may withhold the final
        // AAC packet (its overlap tail): on 62 the kept bytes decoded in full on the Mac 5/5, one packet short in the simulator.
        #expect(abs(original.containerEnd - 8) <= 1 / original.rate, "container end \(original.containerEnd)")
        let packet = original.framesPerPacket
        let completeExtent = original.lastTime >= original.containerEnd - Double(packet) / original.rate - 1 / original.rate
            && original.frames >= 384_000 - packet
        #expect(completeExtent, "joined decode: lastTime \(original.lastTime), frames \(original.frames), container end \(original.containerEnd), packet \(packet)")
        if !completeExtent {
            // Keep the exact bytes, so a short decode can be re-checked on the Mac.
            let kept = FileManager.default.temporaryDirectory.appendingPathComponent("opus-short-\(kind)-\(UUID().uuidString).mp4")
            try? joined.write(to: kept, options: .withoutOverwriting)
            print("NATIVE_OPUS_SHORT kind=\(kind) kept=\(kept.path)")
        }
        #expect(original.energy.allSatisfy { $0 > 1 && $0.isFinite })
        for index in 1..<parts.count {
            let part = parts[index], native = try await Self.decode(part.initialization + part.fragment.bytes)
            let origin = Double(part.firstEncodedSourceSample + Int64(first.configuration.encoderDelay)) / original.rate
            let start = Int(((origin + native.firstTime - original.firstTime) * original.rate).rounded())
            let begin = 4_096, end = min(native.frames - 4_096, 70_000)
            try #require(start >= 0 && end > begin && start + end <= original.frames)
            var error = 0.0, signal = 0.0
            for frame in begin..<end {
                for channel in 0..<native.channels {
                    let actual = Double(native.complete[frame * native.channels + channel])
                    let expected = Double(original.complete[(start + frame) * original.channels + channel])
                    error += (actual - expected) * (actual - expected); signal += expected * expected
                }
            }
            #expect(signal > 0 && error / signal < 0.01)
            print("NATIVE_OPUS_COLD kind=\(kind) interval=\(index) origin=\(origin) first=\(native.firstTime) frames=\(native.frames) relativeSquaredError=\(error / signal)")
        }
        try Self.capture(joined, name: kind + "-joined.mp4")
        try Self.capture(original.complete.withUnsafeBytes { Data($0) }, name: kind + "-native.f32")
    }

    @Test(arguments: kinds)
    func actualVODOwnerPublishesAllTracksAndColdCaptionInterval(kind: String) async throws {
        let url = try Self.fixture(kind)
        let session = try NativeMediaVODSession(maximumVideoLookahead: 0, memoryHeadroom: { true }, readerFactory: { _ in try NativeMediaFileReader(url: url) })
        defer { session.stop() }
        _ = try await session.start(preparingSourceTime: 6.25)
        let master = try #require(String(data: try await session.resource(.master), encoding: .utf8))
        #expect(master.contains("mp4a.40.2") && master.contains("AUDIO=") && master.contains("SUBTITLES="))
        #expect(master.contains("avc1.") && !master.contains("av01"))
        if kind == "AV1Stereo20" {
            let initialization = try await session.resource(.initialization(track: 0))
            let fragment = try await session.resource(.segment(track: 0, sequence: 3))
            try await Self.verifyNativeVideo(initialization + fragment)
        }
        let initialization = try await session.resource(.initialization(track: 1))
        let audio = initialization + (try await session.resource(.segment(track: 1, sequence: 3)))
        let decoded = try await Self.decode(audio)
        #expect(decoded.channels == (kind == "Surround20" ? 6 : 2) && decoded.rate == 48_000)
        #expect(decoded.energy.allSatisfy { $0 > 1 })
        let caption = try #require(String(data: try await session.resource(.subtitle(track: 2, sequence: 3)), encoding: .utf8))
        #expect(caption.contains("Opus native caption 4"))
        let before = session.snapshot.generations
        _ = try await session.resource(.segment(track: 1, sequence: 3))
        #expect(session.snapshot.generations == before)
        await session.shutdown()
        #expect(session.snapshot.activeJobs == 0 && session.snapshot.sourceCacheBytes == 0 && session.snapshot.stopped)
    }

    @Test func controlledRangeOriginRetainsAllTracksAndDrainsOnStop() async throws {
        let source = try Data(contentsOf: Self.fixture("Surround20"))
        let origin = try NativeMediaRangeFixtureServer(media: source)
        defer { origin.stop() }
        let url = try origin.start()
        let stream = Fixtures.stream(url: url.absoluteString, fileName: "NativeMediaOpusSurround20.mkv").markingTrustedConfiguredServerURL()
        let session = try NativeMediaVODSession(maximumVideoLookahead: 0, readerFactory: { pin in
            try NativeMediaHTTPRangeReader(stream: stream, chunkBytes: 4_096, representationPin: pin)
        })
        defer { session.stop() }
        _ = try await session.start(preparingSourceTime: 6.25)
        let master = String(decoding: try await session.resource(.master), as: UTF8.self)
        #expect(master.contains("mp4a.40.2") && master.contains("SUBTITLES="))
        let initialization = try await session.resource(.initialization(track: 1))
        let fragment = try await session.resource(.segment(track: 1, sequence: 3))
        #expect(try await Self.decode(initialization + fragment).channels == 6)
        #expect(origin.receivedRequests.count > 1 && origin.responseBodyByteCount > 0)
        #expect(origin.receivedRequests.allSatisfy { $0.lowercased().contains("range: bytes=") })
        print("NATIVE_OPUS_RANGE requests=\(origin.receivedRequests.count) bodyBytes=\(origin.responseBodyByteCount) sourceBytes=\(source.count)")
        await session.shutdown()
        #expect(session.snapshot.stopped && session.snapshot.activeJobs == 0 && session.snapshot.sourceCacheBytes == 0)
    }

    @Test func rawProducerCannotPublishOpusWithoutItsExplicitConversionOwner() async throws {
        try await Task.detached {
            let input = try NativeMediaInput(reader: NativeMediaFileReader(url: Self.fixture("Stereo20")))
            defer { input.cancel() }
            let producer = try NativeMediaRemuxProducer(input: input)
            var published = false
            #expect(throws: NativeMediaRemuxProducer.Failure.unsupportedTracks) {
                try producer.run { _ in published = true }
            }
            #expect(!published)
        }.value
    }

    @Test func cancellationDoesNotReturnAPartialRendition() async throws {
        try await Task.detached {
            let input = try NativeMediaInput(reader: NativeMediaFileReader(url: Self.fixture("Stereo20")))
            #expect(throws: NativeAudioRendition.Failure.cancelled) {
                try NativeAudioRendition.produce(input: input, trackIndex: 1, interval: 0..<2,
                    fragmentIndex: 1, isCancelled: { true })
            }
        }.value
    }

    @Test func codecDelayMismatchCannotPublishAValidLookingPlaylist() async throws {
        var bytes = try Data(contentsOf: Self.fixture("Stereo20"))
        let range = try #require(bytes.range(of: NativeOpusPolicyTests.stereo))
        bytes[range.lowerBound + 10] = 57
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("opus-delay-\(UUID().uuidString).mkv")
        try bytes.write(to: url, options: .withoutOverwriting)
        defer { try? FileManager.default.removeItem(at: url) }
        let session = try NativeMediaVODSession(maximumVideoLookahead: 0, readerFactory: { _ in try NativeMediaFileReader(url: url) })
        defer { session.stop() }
        do { _ = try await session.start(); Issue.record("Mismatched Opus delay was published") } catch {}
        await session.shutdown()
        #expect(session.snapshot.stopped && session.snapshot.activeJobs == 0 && session.snapshot.cacheBytes == 0)
    }

    private static func fixture(_ kind: String) throws -> URL {
        if let root = ProcessInfo.processInfo.environment["VPSTUDIO_NATIVE_OPUS_FIXTURE_ROOT"] {
            return URL(fileURLWithPath: root).appendingPathComponent("NativeMediaOpus" + kind + ".mkv")
        }
        return try #require(Bundle(for: OpusFixtureBundle.self).url(forResource: "NativeMediaOpus" + kind, withExtension: "mkv"))
    }

    private static func capture(_ bytes: Data, name: String) throws {
        guard let path = ProcessInfo.processInfo.environment["VPSTUDIO_NATIVE_OPUS_OUTPUT_ROOT"] else { return }
        let root = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try bytes.write(to: root.appendingPathComponent(name), options: .atomic)
    }

    private static func verifyNativeVideo(_ bytes: Data) async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("opus-video-\(UUID().uuidString).mp4")
        try bytes.write(to: url, options: .withoutOverwriting)
        defer { try? FileManager.default.removeItem(at: url) }
        let asset = AVURLAsset(url: url), tracks = try await asset.loadTracks(withMediaType: .video)
        let track = try #require(tracks.first), reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange])
        reader.add(output); try #require(reader.startReading())
        defer { reader.cancelReading() }
        var frames = 0, previous: Double?
        while let sample = output.copyNextSampleBuffer() {
            let image = try #require(CMSampleBufferGetImageBuffer(sample))
            #expect(CVPixelBufferGetWidth(image) == 320 && CVPixelBufferGetHeight(image) == 180)
            let time = CMSampleBufferGetPresentationTimeStamp(sample).seconds
            if let previous { #expect(abs(time - previous - 1 / 24.0) < 0.001) }
            previous = time; frames += 1
            try #require(frames <= 48)
        }
        #expect(reader.status == .completed && frames == 48)
    }

    private static func decode(_ bytes: Data) async throws -> OpusPCM {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("opus-native-\(UUID().uuidString).mp4")
        try bytes.write(to: url, options: .withoutOverwriting)
        defer { try? FileManager.default.removeItem(at: url) }
        let asset = AVURLAsset(url: url), tracks = try await asset.loadTracks(withMediaType: .audio)
        let track = try #require(tracks.first), formats = try await track.load(.formatDescriptions)
        let containerEnd = try await track.load(.timeRange).end.seconds
        let format = try #require(formats.first)
        let asbd = try #require(CMAudioFormatDescriptionGetStreamBasicDescription(format)).pointee
        let channels = Int(asbd.mChannelsPerFrame), rate = asbd.mSampleRate
        let framesPerPacket = Int(asbd.mFramesPerPacket)
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [AVFormatIDKey: kAudioFormatLinearPCM,
            AVLinearPCMIsFloatKey: true, AVLinearPCMBitDepthKey: 32, AVLinearPCMIsNonInterleaved: false])
        reader.add(output); try #require(reader.startReading())
        defer { reader.cancelReading() }
        var complete: [Float] = [], frames = 0, first: Double?, last = 0.0
        var energy = [Double](repeating: 0, count: channels)
        while let sample = output.copyNextSampleBuffer() {
            frames += CMSampleBufferGetNumSamples(sample)
            try #require(frames <= 500_000)
            first = first ?? CMSampleBufferGetPresentationTimeStamp(sample).seconds
            last = CMSampleBufferGetPresentationTimeStamp(sample).seconds + CMSampleBufferGetDuration(sample).seconds
            let block = try #require(CMSampleBufferGetDataBuffer(sample)), length = CMBlockBufferGetDataLength(block)
            var data = Data(count: length)
            try #require(data.withUnsafeMutableBytes { CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length, destination: $0.baseAddress!) } == noErr)
            data.withUnsafeBytes { bytes in
                let values = bytes.bindMemory(to: Float.self)
                complete.append(contentsOf: values)
                for (index, value) in values.enumerated() { energy[index % channels] += Double(value) * Double(value) }
            }
        }
        try #require(reader.status == .completed)
        return OpusPCM(channels: channels, rate: rate, frames: frames, firstTime: try #require(first), lastTime: last,
                       containerEnd: containerEnd, framesPerPacket: framesPerPacket, energy: energy, complete: complete)
    }
}

private struct OpusPCM {
    let channels: Int; let rate: Double; let frames: Int; let firstTime: Double; let lastTime: Double
    /// The track's end from its own container (edit list over sample tables), for diagnosis only.
    let containerEnd: Double
    /// The encoded codec's packet (AAC-LC: 1,024 frames).
    let framesPerPacket: Int
    let energy: [Double]; let complete: [Float]
}
private final class OpusFixtureBundle {}
