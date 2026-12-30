import AVFoundation
import AudioToolbox
import Foundation
import Testing
@testable import VPStudio

@Suite("Native ALAC over byte ranges", .serialized)
@MainActor
struct NativeALACConversionTests {
    @Test(arguments: ["Mono16", "Stereo24", "Mono16_88k2", "Stereo24_96k"])
    func indexedALACResumesThroughAVPlayerWithDialogueAndOriginalVideo(profile: String) async throws {
        let fixtureName = "NativeMediaALAC\(profile)"
        let fixtureRoot = ProcessInfo.processInfo.environment["VPSTUDIO_NATIVE_ALAC_FIXTURE_ROOT"]
        let fixture = try #require(fixtureRoot.map {
            URL(fileURLWithPath: $0).appendingPathComponent(fixtureName + ".mkv")
        } ?? Bundle(for: NativeALACFixtureBundle.self).url(forResource: fixtureName, withExtension: "mkv"))
        let media = try Data(contentsOf: fixture)
        let origin = try NativeMediaRangeFixtureServer(media: media, mediaPath: "/movie")
        defer { origin.stop() }
        let stream = StreamInfo(streamURL: try origin.start(), quality: .sd, codec: .h264, audio: .unknown,
            source: .unknown, hdr: .sdr, fileName: "Film.mkv", sizeBytes: Int64(media.count),
            debridService: "test").markingTrustedConfiguredServerURL()
        #expect(PlayerEngineSelector().engineOrder(for: stream, playbackMode: .apple) == [.avPlayer])
        let result = try await AVPlayerEngine(resolveStream: { $0 }).prepare(stream: stream, remuxMatroska: true, sourceTime: 8.25,
            makePlayer: silentFixturePlayer)
        let player = try #require(result.avPlayer)
        let item = try #require(player.currentItem as? NativeMediaVODPlayerItem)
        let owner = item.nativeMediaSession
        defer { player.replaceCurrentItem(with: nil); owner.stop() }
        #expect(result.engineKind == .avPlayer && result.playbackSession == nil && player.rate == 0)

        let master = String(decoding: try await owner.resource(.master), as: UTF8.self)
        let channels = profile.hasPrefix("Mono") ? 1 : 2
        for marker in ["TIME-OFFSET=8.250000,PRECISE=YES", "avc1.", "mp4a.40.2", "wvtt",
                       "Original ALAC \(profile)", "CHANNELS=\"\(channels)\""] {
            #expect(master.contains(marker))
        }
        let chapters = try #require(item.authoredChapters)
        #expect(chapters.map(\.title) == ["Opening", "Conversation"])
        #expect(chapters.map(\.startTime) == [0, 8])
        let captionWindow = try #require(owner.captionWindow(track: 2, at: 8.25))
        _ = try await owner.resource(.subtitle(track: 2, sequence: captionWindow.sequence))
        #expect(owner.captionPresentation(track: 2, at: 8.25)?.text == "Saved-position dialogue.")
        #expect(owner.captionPresentation(track: 2, at: 8.9)?.text == nil)

        let requestsAtPreparation = origin.receivedRequests
        #expect(!requestsAtPreparation.isEmpty)
        #expect(requestsAtPreparation.allSatisfy { $0.lowercased().contains("range: bytes=") })
        // Build later and earlier intervals through independent reads, ending
        // with a deliberately short final coded ALAC packet.
        var segments: [Int: (audio: Data, video: Data)] = [:]
        for sequence in [4, 6, 0, 3, 2, 5, 1] {
            segments[sequence] = try await (owner.resource(.segment(track: 1, sequence: sequence)),
                                            owner.resource(.segment(track: 0, sequence: sequence)))
        }
        var audio = try await owner.resource(.initialization(track: 1))
        var video = try await owner.resource(.initialization(track: 0))
        var lastEnd: Int64?
        for sequence in 0..<7 {
            let part = try #require(segments[sequence])
            let timing = try NativeFragmentTiming(fragment: part.audio)
            if let lastEnd { #expect(timing.decodeTime == lastEnd) }
            lastEnd = timing.decodeTime + timing.duration
            audio.append(part.audio)
            video.append(part.video)
        }
        #expect(owner.snapshot.videoEncodingAttempts == 0)
        let capture = ProcessInfo.processInfo.environment["VPSTUDIO_NATIVE_ALAC_OUTPUT_ROOT"]
        let dir = capture.map { URL(fileURLWithPath: $0, isDirectory: true) } ?? FileManager.default.temporaryDirectory
        let output = dir.appendingPathComponent(capture == nil ? "alac-test-\(UUID()).m4a" : "\(profile)-joined.m4a")
        defer { if capture == nil { try? FileManager.default.removeItem(at: output) } }
        try audio.write(to: output)
        if capture != nil { try video.write(to: dir.appendingPathComponent("\(profile)-copied.mp4")) }
        try await Self.verifyOfflineAudio(output, channels: channels)
        #expect(player.rate == 0)
        player.replaceCurrentItem(with: nil)
        await owner.shutdown()
        #expect(owner.snapshot.activeJobs == 0 && owner.snapshot.stopped)
    }

    private static func verifyOfflineAudio(_ url: URL, channels: Int) async throws {
        let asset = AVURLAsset(url: url)
        let track = try #require(try await asset.loadTracks(withMediaType: .audio).first)
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true, AVLinearPCMIsNonInterleaved: false,
        ])
        reader.add(output)
        try #require(reader.startReading())
        var frames = 0, frameWithSignal = false
        while let sample = output.copyNextSampleBuffer() {
            let desc = try #require(sample.formatDescription.flatMap { CMAudioFormatDescriptionGetStreamBasicDescription($0) })
            #expect(desc.pointee.mSampleRate == 48_000 && desc.pointee.mChannelsPerFrame == channels)
            frames += sample.numSamples
            let block = try #require(sample.dataBuffer)
            var values = [Float](repeating: 0, count: sample.numSamples * channels)
            try #require(values.withUnsafeMutableBytes {
                CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: $0.count, destination: $0.baseAddress!)
            } == noErr)
            #expect(values.allSatisfy { $0.isFinite && abs($0) < 1 })
            frameWithSignal = frameWithSignal || values.contains { abs($0) > 0.2 }
        }
        #expect(reader.status == .completed && frameWithSignal)
        #expect(abs(frames - 581_616) <= 1_024)
    }
}

private final class NativeALACFixtureBundle {}
