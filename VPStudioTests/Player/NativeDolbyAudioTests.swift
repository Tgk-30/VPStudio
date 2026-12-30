import Foundation
import AVFoundation
import AudioToolbox
import CoreVideo
import Testing
@testable import VPStudio

@Suite("Native Dolby remux and playback", .serialized)
struct NativeDolbyAudioTests {
    typealias Producer = NativeMediaRemuxProducer
    static let resources = ["NativeMediaAC3", "NativeMediaEAC3", "NativeMediaMixedDolby", "NativeMediaHighCadenceDolby"]

    @Test func encodedAudioCadenceDoesNotDependOnVideoFrameRate() {
        func track(_ codec: Producer.Codec, rate: Int?) -> Producer.Track {
            Producer.Track(index: 1, codec: codec, timeBase: .init(numerator: 1, denominator: 1_000),
                language: "en", title: nil, isDefault: true, isForced: false, channels: 6, sampleRate: rate)
        }
        #expect(track(.aac, rate: 48_000).audioFrameDuration == 1_024 / 48_000.0)
        #expect(track(.ac3, rate: 48_000).audioFrameDuration == 0.032)
        #expect(track(.eac3, rate: 48_000).audioFrameDuration == 0.032)
        for rate in [nil, -1, 0, 7_999, 192_001] {
            #expect(track(.eac3, rate: rate).audioFrameDuration == nil)
        }
        #expect(track(.h264, rate: 48_000).audioFrameDuration == nil)
    }

    @Test(arguments: resources)
    func packetDerivedHeadersPreserveBothLanguagesAndDecodeNonSilentSixChannelPCM(resource: String) async throws {
        let produced = try await Task.detached { try Self.produce(resource) }.value
        #expect(produced.manifest.tracks.count == 5)
        let audio = produced.manifest.tracks.filter { $0.codec.isAudio }
        #expect(audio.count == 2 && audio.allSatisfy { $0.channels == 6 })
        #expect(Set(audio.compactMap(\.language)) == ["eng", "fra"])
        var signatures: [Data] = []
        for track in audio {
            let header = try #require(produced.resources[.initialization(track: track.index)])
            #expect(header.range(of: Data((track.codec == .ac3 ? "dac3" : "dec3").utf8)) != nil)
            let bytes = (0..<100).reduce(into: header) { data, sequence in
                if let value = produced.resources[.segment(track: track.index, sequence: sequence)] { data.append(value) }
            }
            let decoded = try await Self.decodeAudio(bytes)
            #expect(decoded.channels == 6)
            #expect(decoded.frames >= 570_000 && decoded.frames <= 590_000)
            #expect(decoded.energy > 1, "A ready item or selected-language label cannot establish decoded sound")
            signatures.append(decoded.prefix)
        }
        #expect(signatures.count == 2 && signatures[0] != signatures[1], "The authored languages have different test tones")
    }

    @MainActor @Test(arguments: resources)
    func actualOnDemandHLSKeepsAudioChoicesAndNativeDecodedSeek(resource: String) async throws {
        let fixture = try await Task.detached { try Self.fixture(resource) }.value
        defer { fixture.origin.stop(); fixture.session.stop() }
        let url = try await fixture.session.start(preparingSourceTime: 8.5)
        // At 60fps the audio tail can exceed a video frame. Validate the real
        // final interval too, not only the first and resume neighborhoods.
        _ = try await fixture.session.resource(.segment(track: 0, sequence: 11))
        let master = String(decoding: try await fixture.session.resource(.master), as: UTF8.self)
        #expect(master.contains("CHANNELS=\"6\""))
        #expect(master.components(separatedBy: "#EXT-X-STREAM-INF:").count - 1 == (resource == "NativeMediaMixedDolby" ? 2 : 1))
        if resource == "NativeMediaMixedDolby" {
            #expect(master.contains("AUDIO=\"AUDIO-ac3\"") && master.contains("AUDIO=\"AUDIO-eac3\""))
        }
        let item = AVPlayerItem(url: url)
        let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        item.add(output)
        let player = silentFixturePlayer(item)
        defer { player.pause(); player.replaceCurrentItem(with: nil); item.remove(output) }
        let deadline = ContinuousClock.now + .seconds(15)
        while item.status == .unknown {
            try #require(ContinuousClock.now < deadline, "Dolby HLS startup exceeded its bound")
            try await Task.sleep(for: .milliseconds(25))
        }
        try #require(item.status == .readyToPlay, "Actual Dolby HLS failed: \(String(describing: item.error))")
        let audio = try #require(try await item.asset.loadMediaSelectionGroup(for: .audible))
        let subtitles = try #require(try await item.asset.loadMediaSelectionGroup(for: .legible))
        #expect(audio.options.count == 2 && subtitles.options.count == 2)
        #expect(Set(audio.options.compactMap(\.extendedLanguageTag)) == ["en", "fr"])
        for language in ["fr", "en"] {
            let option = try #require(audio.options.first { $0.extendedLanguageTag == language })
            item.select(option, in: audio)
            #expect(item.currentMediaSelection.selectedMediaOption(in: audio) == option)
        }
        player.play()
        let first = try await NativeMediaLoopbackServerTests().nativePicture(player: player, output: output, after: 0.5)
        #expect(first.time >= 0.5 && first.distinctBytes > 4)
        player.pause()
        try #require(await player.seek(to: CMTime(seconds: 8.5, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero))
        player.play()
        let later = try await NativeMediaLoopbackServerTests().nativePicture(player: player, output: output, after: 8.5)
        #expect(later.time >= 8.5 && later.time < 10 && later.distinctBytes > 4)
        player.pause(); player.replaceCurrentItem(with: nil)
        await fixture.session.shutdown()
        #expect(fixture.session.snapshot.stopped && fixture.session.snapshot.activeJobs == 0)
    }

    private static func fixture(_ resource: String) throws -> DolbyFixture {
        let bytes = try Data(contentsOf: #require(Bundle(for: DolbyBundleMarker.self).url(forResource: resource, withExtension: "mkv")))
        let origin = try NativeMediaRangeFixtureServer(media: bytes)
        do {
            let url = try origin.start()
            let stream = Fixtures.stream(url: url.absoluteString, codec: .h264, audio: resource == "NativeMediaEAC3" ? .eac3 : .ac3,
                fileName: resource + ".mkv").markingTrustedConfiguredServerURL()
            let session = try NativeMediaVODSession { pin in
                try NativeMediaHTTPRangeReader(stream: stream, chunkBytes: 4_096, representationPin: pin)
            }
            return DolbyFixture(origin: origin, session: session, stream: stream)
        } catch { origin.stop(); throw error }
    }

    private static func produce(_ resource: String) throws -> DolbyProduction {
        let fixture = try fixture(resource)
        defer { fixture.origin.stop() }
        let reader = try NativeMediaHTTPRangeReader(stream: fixture.stream, chunkBytes: 4_096)
        let producer = try Producer(input: NativeMediaInput(reader: reader))
        var manifest: Producer.Manifest?, resources: [NativeMediaLoopbackResource: Data] = [:]
        try producer.run { event in
            switch event {
            case .manifest(let value): manifest = value
            case .initialization(let value):
                #expect(!value.bytes.isEmpty)
                #expect(resources[.initialization(track: value.trackIndex)] == nil)
                resources[.initialization(track: value.trackIndex)] = value.bytes
            case .fragment(let value):
                try #require(resources[.initialization(track: value.trackIndex)] != nil, "Delayed configuration must precede media")
                resources[.segment(track: value.trackIndex, sequence: value.sequence)] = value.bytes
            default: break
            }
        }
        return DolbyProduction(manifest: try #require(manifest), resources: resources)
    }

    private static func decodeAudio(_ bytes: Data) async throws -> DolbyPCM {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("native-dolby-\(UUID().uuidString).mp4")
        try bytes.write(to: file, options: .atomic)
        defer { try? FileManager.default.removeItem(at: file) }
        let asset = AVURLAsset(url: file)
        let track = try #require(try await asset.loadTracks(withMediaType: .audio).first)
        let formats = try await track.load(.formatDescriptions)
        let description = try #require(formats.first)
        let channels = Int(try #require(CMAudioFormatDescriptionGetStreamBasicDescription(description)).pointee.mChannelsPerFrame)
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [AVFormatIDKey: kAudioFormatLinearPCM,
            AVLinearPCMIsFloatKey: true, AVLinearPCMBitDepthKey: 32, AVLinearPCMIsNonInterleaved: false])
        reader.add(output); try #require(reader.startReading())
        defer { reader.cancelReading() }
        var frames = 0, energy = 0.0, prefix = Data()
        while let sample = output.copyNextSampleBuffer() {
            frames += CMSampleBufferGetNumSamples(sample)
            try #require(frames < 600_000)
            let block = try #require(CMSampleBufferGetDataBuffer(sample))
            let length = CMBlockBufferGetDataLength(block)
            var data = Data(count: length)
            let result = data.withUnsafeMutableBytes { CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length, destination: $0.baseAddress!) }
            try #require(result == noErr && length.isMultiple(of: 4))
            if prefix.count < 32_768 { prefix.append(data.prefix(32_768 - prefix.count)) }
            data.withUnsafeBytes { raw in
                for value in raw.bindMemory(to: Float.self) { energy += Double(value) * Double(value) }
            }
        }
        try #require(reader.status == .completed, "Native PCM decode failed: \(String(describing: reader.error))")
        return DolbyPCM(channels: channels, frames: frames, energy: energy, prefix: prefix)
    }
}

private struct DolbyFixture: Sendable { let origin: NativeMediaRangeFixtureServer; let session: NativeMediaVODSession; let stream: StreamInfo }
private struct DolbyProduction: Sendable { let manifest: NativeMediaRemuxProducer.Manifest; let resources: [NativeMediaLoopbackResource: Data] }
private struct DolbyPCM: Sendable { let channels: Int; let frames: Int; let energy: Double; let prefix: Data }
private final class DolbyBundleMarker {}
