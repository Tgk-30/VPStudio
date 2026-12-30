import AVFoundation
import Foundation
import Libavcodec
import Libavformat
import Testing
@testable import VPStudio

@Suite("Actual native Vorbis conversion", .serialized)
struct NativeVorbisConversionTests {
    static let kinds = ["Stereo48", "Stereo44", "Stereo96", "Fixed48", "VP9"]

    @Test(arguments: kinds)
    func coldRenditionsRetainTheOriginalClockAndDecodeNatively(kind: String) async throws {
        let parts = try await Task.detached {
            var results: [NativeAudioRendition.Result] = []
            for second in stride(from: 0, to: 8, by: 2) {
                let input = try NativeMediaInput(reader: NativeMediaFileReader(url: Self.fixture(kind)))
                defer { input.cancel() }
                let result = try NativeAudioRendition.produce(input: input, trackIndex: kind == "VP9" ? 1 : 0,
                    interval: Double(second)..<Double(second + 2), fragmentIndex: Int32(second / 2 + 1), anchor: results.first?.configuration.clock)
                results.append(result)
            }
            return results
        }.value
        let first = try #require(parts.first)
        #expect(first.configuration.clock.kind == .vorbis && first.configuration.clock.sourceSample == 0)
        #expect(first.configuration.sampleRate == (kind == "Stereo96" ? 96_000 : 48_000))
        #expect(first.configuration.clock.sampleRate == (kind == "Stereo44" ? 44_100 : kind == "Stereo96" ? 96_000 : 48_000))
        for (index, part) in parts.enumerated() {
            #expect(part.configuration == first.configuration && part.initialization == first.initialization)
            if index > 0 { #expect(parts[index - 1].encodedSourceEndSample == part.firstEncodedSourceSample) }
        }
        let joined = first.initialization + parts.reduce(into: Data()) { $0.append($1.fragment.bytes) }
        let pcm = try await NativeAudioTranscoderTests.decode(joined, collectAll: true)
        let exactLength = pcm.frames == Int(8 * pcm.rate)
        let exactEnds = abs(pcm.firstTime) <= 1 / pcm.rate && abs(pcm.lastTime - 8) <= 1 / pcm.rate
        // Rare in a full test process: say what was produced and whether the
        // same bytes decode the same way again (converter or system decoder).
        var measured = "\(pcm.frames) frames at \(pcm.rate) Hz, first \(pcm.firstTime) s, last \(pcm.lastTime) s; parts "
            + parts.map { "\($0.firstEncodedSourceSample)..<\($0.encodedSourceEndSample) "
                + "(\($0.fragment.timing.sampleCount) packets from \($0.fragment.timing.decodeTime), \($0.sourcePacketsRead) read)" }
                .joined(separator: ", ")
        if !exactLength || !exactEnds {
            let again = try await NativeAudioTranscoderTests.decode(joined, collectAll: false)
            measured += "; decoded again: \(again.frames) frames, first \(again.firstTime) s, last \(again.lastTime) s"
        }
        #expect(pcm.channels == 2 && exactLength, "\(measured)")
        #expect(exactEnds, "\(measured)")
        #expect(pcm.energy.allSatisfy { $0.isFinite && $0 > 1 })
        for part in parts.dropFirst() {
            let cold = try await NativeAudioTranscoderTests.decode(part.initialization + part.fragment.bytes, collectAll: true)
            let origin = Double(part.firstEncodedSourceSample + Int64(first.configuration.encoderDelay)) / pcm.rate
            let start = Int(((origin + cold.firstTime - pcm.firstTime) * pcm.rate).rounded())
            let begin = 4_096, end = min(cold.frames - 4_096, 70_000)
            try #require(start >= 0 && end > begin && start + end <= pcm.frames)
            var error = 0.0, energy = 0.0
            for frame in begin..<end {
                for channel in 0..<cold.channels {
                    let actual = Double(cold.complete[frame * cold.channels + channel])
                    let reference = Double(pcm.complete[(start + frame) * pcm.channels + channel])
                    error += (actual - reference) * (actual - reference); energy += reference * reference
                }
            }
            #expect(energy > 0 && error / energy < 0.01)
        }
        if let root = ProcessInfo.processInfo.environment["VPSTUDIO_VORBIS_OUTPUT_ROOT"] {
            let directory = URL(fileURLWithPath: root); try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try joined.write(to: directory.appendingPathComponent(kind + ".mp4"))
            try pcm.complete.withUnsafeBytes { Data($0) }.write(to: directory.appendingPathComponent(kind + ".f32"))
        }
    }

    @Test func explicitWebMOwnerPublishesConvertedVideoAudioAndBothCaptions() async throws {
        let url = try Self.fixture("VP9")
        let session = try NativeMediaVODSession(maximumVideoLookahead: 0, memoryHeadroom: { true }, readerFactory: { _ in try NativeMediaFileReader(url: url) })
        defer { session.stop() }
        _ = try await session.start(preparingSourceTime: 6.25)
        let master = try #require(String(data: try await session.resource(.master), encoding: .utf8))
        #expect(master.contains("mp4a.40.2") && master.contains("avc1.") && master.contains("SUBTITLES="))
        let initialization = try await session.resource(.initialization(track: 1))
        let audio = try await session.resource(.segment(track: 1, sequence: 3))
        let pcm = try await NativeAudioTranscoderTests.decode(initialization + audio, collectAll: true)
        #expect(pcm.frames > 80_000 && pcm.energy.allSatisfy { $0 > 1 })
        for track in [2, 3] {
            let cues = try #require(String(data: try await session.resource(.subtitle(track: Int32(track), sequence: 2)), encoding: .utf8))
            #expect(cues.hasPrefix("WEBVTT") && cues.contains("-->") && cues.contains("<v "))
        }
    }

    @Test func invalidHeadersAndMismatchedColdAnchorsFailClosed() async throws {
        try await Task.detached {
            let input = try NativeMediaInput(reader: NativeMediaFileReader(url: Self.fixture("Stereo96")))
            defer { input.cancel() }
            try input.withContext { context in
                let stream = try #require(context.pointee.streams[0]), par = stream.pointee.codecpar!.pointee
                let bytes = Data(bytes: par.extradata!, count: Int(par.extradata_size))
                try NativeVorbisPacketClock.validateMatroska(bytes, sampleRate: 96_000, channels: 2,
                    delayNanoseconds: 1_333_333, prerollNanoseconds: 0, authoredChannels: 2)
                for delay: Int64 in [-1, 1, 6_500_000, Int64.max] {
                    #expect(throws: (any Error).self) { try NativeVorbisPacketClock.validateMatroska(bytes, sampleRate: 96_000,
                        channels: 2, delayNanoseconds: delay, prerollNanoseconds: 0, authoredChannels: 2) }
                }
                for data in [Data(), Data(bytes.prefix(40)), Data([0]) + bytes.dropFirst()] {
                    #expect(throws: (any Error).self) { try NativeVorbisPacketClock(codecPrivate: data, sampleRate: 96_000, channels: 2, timestampTolerance: 97, anchor: nil) }
                }
                for rate: Int32 in [44_100, 48_000] {
                    #expect(throws: (any Error).self) { try NativeVorbisPacketClock(codecPrivate: bytes, sampleRate: rate, channels: 2, timestampTolerance: 97, anchor: nil) }
                }
                for sample in [Int64.min, Int64.max] {
                    let bad = NativeAudioSourceClock.Anchor(kind: .vorbis, sampleRate: 96_000, sourceSample: sample, codedSample: nil, frameSamples: 64)
                    #expect(throws: (any Error).self) { try NativeVorbisPacketClock(codecPrivate: bytes, sampleRate: 96_000, channels: 2, timestampTolerance: 97, anchor: bad) }
                }
            }
        }.value
    }

    @Test func coldVariableWindowsResolveAgainstTheOriginalQuantizationPhase() async throws {
        try await Task.detached {
            let (bytes, packets) = try Self.packets()
            let original = try NativeVorbisPacketClock(codecPrivate: bytes, sampleRate: 96_000, channels: 2, timestampTolerance: 97, anchor: nil)
            var exact: [Int64] = []
            for packet in packets { exact += try Self.accept(original, packet)?.map(\.sample) ?? [] }
            try #require(exact.count == packets.count)
            let anchor = try #require(original.anchor)
            #expect(anchor.vorbisTimestampBias!.count < 64)
            for start in [70, 101, 130] {
                let cold = try NativeVorbisPacketClock(codecPrivate: bytes, sampleRate: 96_000, channels: 2, timestampTolerance: 97, anchor: anchor)
                var actual: [Int64] = []
                for packet in packets.dropFirst(start) { actual += try Self.accept(cold, packet)?.map(\.sample) ?? [] }
                #expect(actual.count == packets.count - start)
                #expect(Array(actual.dropFirst()) == Array(exact.dropFirst(start + 1)))
                #expect(cold.anchor == anchor)
            }
            let shifted = try NativeVorbisPacketClock(codecPrivate: bytes, sampleRate: 96_000, channels: 2, timestampTolerance: 97, anchor: nil)
            for packet in packets { _ = try Self.accept(shifted, (packet.bytes, packet.sample + 7 * 96_000)) }
            let epoch = try #require(shifted.anchor).sourceSample
            let expectedEpoch: Int64 = 672_000
            #expect(epoch == expectedEpoch)
        }.value
    }

    @Test func ambiguityAndTimestampDiscontinuitiesCannotBeGuessedIntoAudio() async throws {
        try await Task.detached {
            let (bytes, packets) = try Self.packets()
            let broad = NativeAudioSourceClock.Anchor(kind: .vorbis, sampleRate: 96_000, sourceSample: 0,
                codedSample: nil, frameSamples: 64, vorbisTimestampBias: -49...49)
            let ambiguous = try NativeVorbisPacketClock(codecPrivate: bytes, sampleRate: 96_000, channels: 2, timestampTolerance: 97, anchor: broad)
            var rejected = false
            for index in 0..<33 {
                let sample = Int64((Double(31_040 + index * 1_024) / 96).rounded()) * 96
                do { #expect(try Self.accept(ambiguous, (packets[10].bytes, sample))?.count == nil) }
                catch { rejected = true; break }
            }
            #expect(rejected)
            let clock = try NativeVorbisPacketClock(codecPrivate: bytes, sampleRate: 96_000, channels: 2, timestampTolerance: 97, anchor: nil)
            for packet in packets.prefix(20) { _ = try Self.accept(clock, packet) }
            #expect(throws: (any Error).self) { try Self.accept(clock, (packets[20].bytes, packets[20].sample + 96_000)) }
        }.value
    }

    @Test func unownedPublicationAndCancellationReturnNoPartialMovie() async throws {
        try await Task.detached {
            let input = try NativeMediaInput(reader: NativeMediaFileReader(url: Self.fixture("VP9")))
            defer { input.cancel() }
            let producer = try NativeMediaRemuxProducer(input: input, stagedVP9VideoIndex: 0)
            var published = false
            #expect(throws: NativeMediaRemuxProducer.Failure.unsupportedTracks) { try producer.run { _ in published = true } }
            #expect(!published)
            let cancelled = try NativeMediaInput(reader: NativeMediaFileReader(url: Self.fixture("Stereo48")))
            #expect(throws: NativeAudioRendition.Failure.cancelled) {
                try NativeAudioRendition.produce(input: cancelled, trackIndex: 0, interval: 0..<2, fragmentIndex: 1, isCancelled: { true })
            }
        }.value
    }

    private static func accept(_ clock: NativeVorbisPacketClock, _ packet: (bytes: Data, sample: Int64)) throws -> [NativeVorbisPacketClock.Timing]? {
        try packet.bytes.withUnsafeBytes { try clock.accept($0.bindMemory(to: UInt8.self).baseAddress!, count: Int32($0.count), approximateSample: packet.sample) }
    }

    private static func packets() throws -> (Data, [(bytes: Data, sample: Int64)]) {
        let input = try NativeMediaInput(reader: NativeMediaFileReader(url: fixture("Stereo96")))
        defer { input.cancel() }
        return try input.withContext { context in
            let stream = context.pointee.streams[0]!, par = stream.pointee.codecpar!.pointee
            let bytes = Data(bytes: par.extradata!, count: Int(par.extradata_size))
            var allocated = av_packet_alloc(); defer { av_packet_free(&allocated) }
            let packet = try #require(allocated)
            var result: [(bytes: Data, sample: Int64)] = []
            while result.count < 180, av_read_frame(context, packet) >= 0 {
                defer { av_packet_unref(packet) }
                guard packet.pointee.stream_index == 0 else { continue }
                result.append((Data(bytes: packet.pointee.data!, count: Int(packet.pointee.size)), packet.pointee.pts * 96))
            }
            try #require(result.count == 180)
            return (bytes, result)
        }
    }

    static func fixture(_ kind: String) throws -> URL {
        let ext = kind == "VP9" ? "webm" : "mkv"
        let source = TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/NativeMedia/NativeMediaVorbis" + kind + "." + ext)
        if FileManager.default.fileExists(atPath: source.path) { return source }
        return try #require(Bundle(for: VorbisFixtureBundle.self).url(forResource: "NativeMediaVorbis" + kind, withExtension: ext))
    }
}
private final class VorbisFixtureBundle {}
