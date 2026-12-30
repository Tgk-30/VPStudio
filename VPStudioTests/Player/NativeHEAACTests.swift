import AVFoundation
import AudioToolbox
import Foundation
import Testing
@testable import VPStudio

@Suite("Native AAC configuration")
struct NativeAACAudioConfigurationTests {
    @Test func readsBothSignalingStylesAndDistinguishesOrdinaryAAC() throws {
        let backwardCompatible = try #require(NativeAACAudioConfiguration(Data([0x13, 0x10, 0x56, 0xe5, 0x98])))
        let explicit = ASC([(5, 5), (6, 4), (2, 4), (3, 4), (2, 5), (0, 3)])
        #expect(backwardCompatible == .highEfficiency(outputSampleRate: 48_000))
        #expect(NativeAACAudioConfiguration(explicit) == backwardCompatible)
        #expect(backwardCompatible.profile(sampleRate: 48_000, channels: 2) == .highEfficiency)
        #expect(backwardCompatible.profile(sampleRate: 24_000, channels: 2) == nil)
        #expect(backwardCompatible.profile(sampleRate: 48_000, channels: 1) == nil)
        #expect(NativeAACAudioConfiguration(Data([0x11, 0x88])) == .lowComplexity)
        #expect(NativeAACAudioConfiguration(Data([0x11, 0x88, 0x56, 0xe5, 0x00])) == .lowComplexity)
    }

    @Test func readsParametricStereoWithoutConfusingItsMonoCoreForThePresentation() {
        let ps = Data([0x13, 0x08, 0x56, 0xe5, 0x9d, 0x48, 0x80])
        let explicit = ASC([(29, 5), (6, 4), (1, 4), (3, 4), (2, 5), (0, 3)])
        let format = NativeAACAudioConfiguration.highEfficiencyV2(outputSampleRate: 48_000)
        #expect(NativeAACAudioConfiguration(ps) == format)
        #expect(NativeAACAudioConfiguration(explicit) == format)
        #expect(format.profile(sampleRate: 48_000, channels: 2) == .highEfficiencyV2)
        #expect(format.profile(sampleRate: 48_000, channels: 1) == nil)
        #expect(format.profile(sampleRate: 24_000, channels: 1) == nil)
        #expect(NativeAACAudioConfiguration.Profile.highEfficiencyV2.samplesPerPacket == 2_048)
        #expect(NativeAACAudioConfiguration.Profile.highEfficiencyV2.hlsCodec == "mp4a.40.29")
    }

    @Test func rejectsMalformedAndContradictoryStereoSignalingWithoutCallingItLC() {
        let sbr: [(Int, Int)] = [(2, 5), (6, 4), (2, 4), (0, 3), (0x2b7, 11), (5, 5), (1, 1)]
        let invalid = [
            ASC(sbr), ASC(sbr + [(4, 4)]), ASC(sbr + [(3, 4), (0x548, 11), (1, 1)]),
            ASC([(29, 5), (6, 4), (2, 4), (3, 4), (2, 5), (0, 3)]),
            ASC([(29, 5), (6, 4), (1, 4), (3, 4), (2, 5), (0, 3), (0x548, 11), (0, 1)]),
            ASC([(2, 5), (6, 4), (1, 4), (0, 3), (0x2b7, 11), (5, 5), (0, 1), (0x548, 11), (1, 1)]),
            ASC([(5, 5), (6, 4), (2, 4), (3, 4), (2, 5), (4, 3)]),
            Data(repeating: 0x11, count: 65),
        ]
        for bytes in invalid { #expect(NativeAACAudioConfiguration(bytes) == nil) }
        #expect(NativeAACAudioConfiguration(ASC(sbr + [(3, 4), (0x548, 11), (0, 1)])) == .highEfficiency(outputSampleRate: 48_000))
    }

    private func ASC(_ fields: [(Int, Int)]) -> Data {
        var bits = fields.flatMap { value, width in (0..<width).reversed().map { (value >> $0) & 1 } }
        while !bits.count.isMultiple(of: 8) { bits.append(0) }
        return Data(stride(from: 0, to: bits.count, by: 8).map { offset in
            bits[offset..<offset + 8].reduce(UInt8(0)) { ($0 << 1) | UInt8($1) }
        })
    }
}

@Suite("Native Matroska HE-AAC", .serialized)
@MainActor
struct NativeHEAACTests {
    @Test(arguments: ["NativeHEAACMovie", "NativeHEAACAlternateTail", "NativeHEAACv2Movie", "NativeHEAACv2PrimedCompanion"])
    func extensionlessResumeKeepsBothAudioTracksAndCaptionsWithoutPlaying(_ name: String) async throws {
        let file = try #require(Bundle(for: FixtureMarker.self).url(forResource: name, withExtension: "mkv"))
        let original = try Data(contentsOf: file)
        let parametricStereo = name.hasPrefix("NativeHEAACv2")
        let primedCompanion = name == "NativeHEAACv2PrimedCompanion"
        let origin = try NativeMediaRangeFixtureServer(media: original)
        defer { origin.stop() }
        let url = try origin.start()
        #expect(url.pathExtension.isEmpty)
        let stream = Fixtures.stream(url: url.absoluteString, codec: .h264, fileName: file.lastPathComponent)
            .markingTrustedConfiguredServerURL()
        let prepared = try await AVPlayerEngine().prepare(stream: stream, remuxMatroska: true, sourceTime: 5.35,
            makePlayer: silentFixturePlayer)
        let player = try #require(prepared.avPlayer)
        let item = try #require(player.currentItem as? NativeMediaVODPlayerItem)
        let session = item.nativeMediaSession
        defer { session.stop(); player.replaceCurrentItem(with: nil) }
        #expect(prepared.engineKind == .avPlayer && player.rate == 0)
        let master = String(decoding: try await session.resource(.master), as: UTF8.self)
        #expect(master.contains("#EXT-X-START:TIME-OFFSET=5.350000,PRECISE=YES"))
        #expect(master.contains(parametricStereo ? ",mp4a.40.2,mp4a.40.29,wvtt\"" : ",mp4a.40.2,mp4a.40.5,wvtt\""))
        #expect(master.components(separatedBy: "#EXT-X-STREAM-INF:").count == 2)
        let audible = try #require(try await item.asset.loadMediaSelectionGroup(for: .audible))
        let legible = try #require(try await item.asset.loadMediaSelectionGroup(for: .legible))
        #expect(Set(audible.options.compactMap(\.extendedLanguageTag)) == ["en", "ja"])
        #expect(legible.options.compactMap(\.extendedLanguageTag) == ["fr"])
        for language in ["en", "ja"] {
            let option = try #require(audible.options.first { $0.extendedLanguageTag == language })
            item.select(option, in: audible)
            #expect(item.currentMediaSelection.selectedMediaOption(in: audible) == option)
        }
        let caption = String(decoding: try await session.resource(.subtitle(track: 3, sequence: 5)), as: UTF8.self)
        #expect(caption.contains("Native French cue 2"))
        if parametricStereo {
            let source = NativeLoadedSubtitleHLS.Source(id: 13, name: "Italian import", language: "it", offset: 0,
                cues: [.init(id: 1, startTime: 5.2, endTime: 5.9, text: "TESTO ITALIANO")])
            let preparedCaptions = try await NativeLoadedSubtitleRendition.prepareHLS(original: item, sources: [source],
                preferredID: 13, sourceTime: 5.35)
            let alternate = try #require(preparedCaptions.item as? NativeMediaVODPlayerItem)
            #expect(alternate.nativeMediaSession === session)
            let group = try #require(try await alternate.asset.loadMediaSelectionGroup(for: .audible))
            #expect(Set(group.options.compactMap(\.extendedLanguageTag)) == ["en", "ja"])
            #expect(preparedCaptions.loadedID(for: try #require(preparedCaptions.preferredLoadedOption)) == 13)
            #expect(preparedCaptions.group.options.count == 2)
            #expect(player.currentItem === item && player.rate == 0)
        }

        let output = ProcessInfo.processInfo.environment["VPSTUDIO_HEAAC_EXPORT"]
            .map { URL(fileURLWithPath: $0, isDirectory: true).appendingPathComponent(name, isDirectory: true) }
        if let output {
            try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
            try master.write(to: output.appendingPathComponent("master.m3u8"), atomically: true, encoding: .utf8)
            try caption.write(to: output.appendingPathComponent("s5.vtt"), atomically: true, encoding: .utf8)
        }
        for track: Int32 in [0, 1, 2] {
            let initBytes = try await session.resource(.initialization(track: track))
            let playlist = String(decoding: try await session.resource(.playlist(track: track)), as: UTF8.self)
            let segments = playlist.split(separator: "\n").filter { $0.hasSuffix(".m4s") }
            try #require(segments.count >= 11)
            // Cold resume, EOF, and a backwards request must all preserve
            // this track's clock. Assemble them in authored order afterwards.
            let order = [5, segments.count - 1] + segments.indices.filter { $0 != 5 && $0 != segments.count - 1 }
            var bytes = Array(repeating: Data(), count: segments.count)
            for index in order {
                do {
                    bytes[index] = try await session.resource(.segment(track: track, sequence: index))
                } catch {
                    Issue.record("Track \(track), segment \(index) failed: \(error)")
                    return
                }
            }
            let movie = bytes.reduce(into: initBytes) { $0.append($1) }
            if let output { try movie.write(to: output.appendingPathComponent("track\(track).mp4"), options: .atomic) }
            if track == 2 { try await verifyDecodedStereoHEAAC(movie) }
            if track == 1, primedCompanion {
                #expect(try NativeFragmentTiming(fragment: bytes[0]).decodeTime == 0)
                #expect(playlist.contains("#EXTINF:0.999667,\ns0.m4s"))
                try await verifyDecodedAACCompanion(movie)
            }
        }
        #expect(session.snapshot.videoEncodingAttempts == 0)
        #expect(origin.receivedRequests.contains { $0.lowercased().contains("\r\nrange: bytes=") })
        #expect(try Data(contentsOf: file) == original)
        #expect(player.rate == 0)
        await AVPlayerEngine.discardPreparedSession(prepared)
        #expect(session.snapshot.stopped && session.snapshot.activeJobs == 0)
    }

    @Test func aMateriallyShortAlternateStillDeliversItsLastSoundInsteadOfFreezingTheEnding() async throws {
        let file = try #require(Bundle(for: FixtureMarker.self).url(forResource: "NativeHEAACShortAlternate", withExtension: "mkv"))
        let stream = Fixtures.stream(url: file.absoluteString, codec: .h264, fileName: file.lastPathComponent)
        let session = try NativeMediaVODSession(stream: stream)
        defer { session.stop() }
        _ = try await session.start(preparingSourceTime: 5.35)
        let playlist = String(decoding: try await session.resource(.playlist(track: 1)), as: UTF8.self)
        let sequences = playlist.split(separator: "\n").filter { $0.hasSuffix(".m4s") }
        try #require(sequences.count == 12)
        #expect(try await session.resource(.segment(track: 1, sequence: 10)).count > 0)
        // Refusing this fragment stopped the picture just before its end.
        // The shorter sound is served whole and keeps its authored start.
        let last = try await session.resource(.segment(track: 1, sequence: 11))
        let previous = try NativeFragmentTiming(fragment: try await session.resource(.segment(track: 1, sequence: 10)))
        let timing = try NativeFragmentTiming(fragment: last)
        #expect(timing.duration > 0 && timing.decodeTime >= previous.decodeTime + previous.duration)
        await session.shutdown()
        #expect(session.snapshot.stopped && session.snapshot.activeJobs == 0)
    }

    @Test func parametricStereoRejectsAnAuthoredOutputRateThatContradictsTheBitstream() async throws {
        let file = try #require(Bundle(for: FixtureMarker.self).url(forResource: "NativeHEAACv2Movie", withExtension: "mkv"))
        var movie = try Data(contentsOf: file)
        // The FFmpeg-authored synthetic fixture has one OutputSamplingFrequency
        // field. Keep the EBML, cue offsets and coded packets intact in this control.
        let field = Data([0x78, 0xb5, 0x88, 0x40, 0xe7, 0x70, 0, 0, 0, 0, 0])
        let range = try #require(movie.range(of: field))
        try #require(movie.range(of: field, in: range.upperBound..<movie.count) == nil)
        movie.replaceSubrange(range, with: [0x78, 0xb5, 0x88, 0x40, 0xe5, 0x88, 0x80, 0, 0, 0, 0])
        // The optional Tracks CRC must not be the reason this companion fails.
        let tracksStart = Data([0x16, 0x54, 0xae, 0x6b])
        var tracksCRC = try #require(movie.range(of: tracksStart, in: 128..<range.lowerBound)).upperBound
        let sizePrefix = movie[tracksCRC]
        tracksCRC += sizePrefix.leadingZeroBitCount + 1
        try #require(movie[tracksCRC] == 0xbf && movie[tracksCRC + 1] == 0x84)
        movie[tracksCRC] = 0xec // Void with the same extent as CRC-32.
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("contradictory-ps-\(UUID()).mkv")
        try movie.write(to: url, options: .atomic)
        defer { try? FileManager.default.removeItem(at: url) }
        let stream = Fixtures.stream(url: url.absoluteString, codec: .h264, fileName: url.lastPathComponent)
        let session = try NativeMediaVODSession(stream: stream)
        defer { session.stop() }
        await #expect(throws: NativeMediaVODPlan.Failure.unsupportedCodec) {
            _ = try await session.start(preparingSourceTime: 5.35)
        }
        await session.shutdown()
        #expect(session.snapshot.stopped && session.snapshot.activeJobs == 0)
    }

    @Test func parametricStereoRejectsACompanionDelayThatIsNotOneAACAccessUnit() async throws {
        let file = try #require(Bundle(for: FixtureMarker.self).url(forResource: "NativeHEAACv2PrimedCompanion", withExtension: "mkv"))
        var movie = try Data(contentsOf: file)
        let field = Data([0x56, 0xaa, 0x84, 0x01, 0x45, 0x85, 0x55])
        let range = try #require(movie.range(of: field))
        // Keep the packet inventory and cue offsets fixed, but author 22 ms.
        movie.replaceSubrange(range, with: [0x56, 0xaa, 0x84, 0x01, 0x4f, 0xb1, 0x80])
        let tracksStart = Data([0x16, 0x54, 0xae, 0x6b])
        var tracksCRC = try #require(movie.range(of: tracksStart, in: 128..<range.lowerBound)).upperBound
        tracksCRC += movie[tracksCRC].leadingZeroBitCount + 1
        try #require(movie[tracksCRC] == 0xbf && movie[tracksCRC + 1] == 0x84)
        movie[tracksCRC] = 0xec
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("wrong-aac-lead-\(UUID()).mkv")
        try movie.write(to: url, options: .atomic)
        defer { try? FileManager.default.removeItem(at: url) }
        let stream = Fixtures.stream(url: url.absoluteString, codec: .h264, fileName: url.lastPathComponent)
        let session = try NativeMediaVODSession(stream: stream)
        defer { session.stop() }
        await #expect(throws: NativeMediaVODPlan.Failure.unsupportedCodec) {
            _ = try await session.start(preparingSourceTime: 5.35)
        }
        await session.shutdown()
        #expect(session.snapshot.stopped && session.snapshot.activeJobs == 0)
    }

    private func verifyDecodedAACCompanion(_ data: Data) async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("native-aac-lead-\(UUID()).mp4")
        try data.write(to: url, options: .atomic)
        defer { try? FileManager.default.removeItem(at: url) }
        let asset = AVURLAsset(url: url)
        let track = try #require(try await asset.loadTracks(withMediaType: .audio).first)
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [AVFormatIDKey: kAudioFormatLinearPCM,
            AVLinearPCMIsFloatKey: true, AVLinearPCMBitDepthKey: 32, AVLinearPCMIsNonInterleaved: false])
        reader.add(output)
        try #require(reader.startReading())
        defer { reader.cancelReading() }
        var frames = 0, firstContentFrame: Int?
        while let sample = output.copyNextSampleBuffer() {
            let count = CMSampleBufferGetNumSamples(sample)
            try #require(count > 0 && frames + count < 600_000)
            let time = CMSampleBufferGetPresentationTimeStamp(sample)
            #expect(CMTimeConvertScale(time, timescale: 48_000, method: .roundHalfAwayFromZero).value == Int64(frames))
            if firstContentFrame == nil {
                let format = try #require(CMSampleBufferGetFormatDescription(sample))
                let description = try #require(CMAudioFormatDescriptionGetStreamBasicDescription(format)).pointee
                #expect(description.mSampleRate == 48_000 && description.mChannelsPerFrame == 1)
                let block = try #require(CMSampleBufferGetDataBuffer(sample))
                var pcm = Array(repeating: Float(0), count: count)
                let status = pcm.withUnsafeMutableBytes {
                    CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: $0.count, destination: $0.baseAddress!)
                }
                try #require(status == noErr)
                if let sampleIndex = pcm.firstIndex(where: { $0 != 0 }) { firstContentFrame = frames + sampleIndex }
            }
            frames += count
        }
        #expect(reader.status == .completed)
        // 83 ms common presentation shift plus the 16-sample fraction
        // lost when the source demuxer rounds the primer to -21 ms.
        #expect(firstContentFrame == 4_000)
        #expect(frames - 4_000 == 576_512)
    }

    private func verifyDecodedStereoHEAAC(_ data: Data) async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("native-he-aac-\(UUID()).mp4")
        try data.write(to: url, options: .atomic)
        defer { try? FileManager.default.removeItem(at: url) }
        let asset = AVURLAsset(url: url)
        let track = try #require(try await asset.loadTracks(withMediaType: .audio).first)
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [AVFormatIDKey: kAudioFormatLinearPCM,
            AVLinearPCMIsFloatKey: true, AVLinearPCMBitDepthKey: 32, AVLinearPCMIsNonInterleaved: false])
        reader.add(output)
        try #require(reader.startReading())
        defer { reader.cancelReading() }
        let first = try #require(output.copyNextSampleBuffer())
        let format = try #require(CMSampleBufferGetFormatDescription(first))
        let description = try #require(CMAudioFormatDescriptionGetStreamBasicDescription(format)).pointee
        #expect(description.mSampleRate == 48_000 && description.mChannelsPerFrame == 2)
        var frames = CMSampleBufferGetNumSamples(first)
        while let sample = output.copyNextSampleBuffer() {
            frames += CMSampleBufferGetNumSamples(sample)
            try #require(frames < 600_000)
        }
        #expect(reader.status == .completed)
        #expect((570_000...580_000).contains(frames))
    }

    private final class FixtureMarker {}
}
