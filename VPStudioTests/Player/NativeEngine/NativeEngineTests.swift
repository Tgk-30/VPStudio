import AudioToolbox
import AVFoundation
import CoreMedia
import Foundation
import Libavcodec
import Libavformat
import Libavutil
import Testing
import UIKit
@testable import VPStudio

private final class NativeEngineFixtureMarker {}

enum NativeEngineFixtures {
    static func url(_ name: String) throws -> URL {
        let parts = name.split(separator: ".", maxSplits: 1).map(String.init)
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let url = Bundle(for: NativeEngineFixtureMarker.self).url(forResource: parts[0], withExtension: parts[1])
            ?? root.appendingPathComponent("VPStudioTests/Fixtures/NativeMedia/\(name)")
        return try #require(FileManager.default.fileExists(atPath: url.path) ? url : nil)
    }

    static func container(_ name: String) -> NativeMediaInput.Container {
        switch (name as NSString).pathExtension.lowercased() {
        case "mp4", "m4v", "mov": .isoBaseMedia
        case "avi": .avi
        default: .matroska
        }
    }

    /// Opens on a background thread, as the engine requires.
    static func input(_ name: String) async throws -> NativeMediaInput {
        let url = try url(name)
        let container = container(name)
        return try await Task.detached {
            try NativeMediaInput(reader: NativeMediaFileReader(url: url, representationPin: .init()), container: container)
        }.value
    }

    static func pipeline(_ name: String, audio: Int32? = nil) async throws
        -> (NativeEnginePipeline, NativeEnginePipeline.Opened) {
        let input = try await input(name)
        let pipeline = NativeEnginePipeline(input: input)
        let opened = try await Task.detached { try pipeline.open(preferredAudio: audio) }.value
        return (pipeline, opened)
    }

    /// Polls until `condition` holds or the timeout passes.
    @MainActor
    static func wait(_ seconds: Double, _ condition: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(25))
        }
        let ready = condition()
        if !ready { VPSessionFixture.reportTimeout() }
        return ready
    }
}

// MARK: - Video description calibration

@Suite("Native engine video calibration")
struct NativeEngineVideoCalibrationTests {
    private func description(_ name: String) async throws -> CMVideoFormatDescription {
        let input = try await NativeEngineFixtures.input(name)
        return try await Task.detached {
            try input.withContext { context in
                let streams = try #require(context.pointee.streams)
                let video = try #require((0..<Int(context.pointee.nb_streams)).compactMap { streams[$0] }
                    .first { $0.pointee.codecpar.pointee.codec_type == AVMEDIA_TYPE_VIDEO })
                return try #require(try NativeEngineVideoFormat.compressedDescription(for: video))
            }
        }.value
    }

    private func ext(_ d: CMFormatDescription, _ key: CFString) -> Any? {
        CMFormatDescriptionGetExtension(d, extensionKey: key)
    }

    @Test func hdr10CarriesPQBT2020AndItsStaticMetadata() async throws {
        let d = try await description("NativeMedia4KHDR10OpenGOPClock80.mkv")
        #expect(CMFormatDescriptionGetMediaSubType(d) == kCMVideoCodecType_HEVC)
        #expect(ext(d, kCMFormatDescriptionExtension_TransferFunction) as? String
            == kCMFormatDescriptionTransferFunction_SMPTE_ST_2084_PQ as String)
        #expect(ext(d, kCMFormatDescriptionExtension_ColorPrimaries) as? String
            == kCMFormatDescriptionColorPrimaries_ITU_R_2020 as String)
        #expect(ext(d, kCMFormatDescriptionExtension_YCbCrMatrix) as? String
            == kCMFormatDescriptionYCbCrMatrix_ITU_R_2020 as String)
        let dims = CMVideoFormatDescriptionGetDimensions(d)
        #expect(dims.width == 3840 && dims.height == 2160)
    }

    @Test func hlgIsDescribedAsHLG() async throws {
        let d = try await description("NativeMedia4KHLGClock.mkv")
        #expect(ext(d, kCMFormatDescriptionExtension_TransferFunction) as? String
            == kCMFormatDescriptionTransferFunction_ITU_R_2100_HLG as String)
    }

    @Test func dolbyVisionProfile8KeepsItsConfigurationRecord() async throws {
        for name in ["NativeMediaDolby81.mkv", "NativeMediaDolby84.mkv"] {
            let d = try await description(name)
            let atoms = try #require(ext(d, kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms) as? [String: Any])
            let record = try #require(atoms["dvcC"] as? Data ?? atoms["dvvC"] as? Data, "\(name)")
            #expect(record.count == 24)
            #expect(record[2] >> 1 == 8, "\(name) profile")
            #expect(atoms["hvcC"] is Data)
            // Profile 8 is backward compatible: stays hvc1 so HDR10/HLG shows where DV can't.
            #expect(CMFormatDescriptionGetMediaSubType(d) == kCMVideoCodecType_HEVC)
        }
    }

    @Test func dolbyVisionRecordBitLayout() {
        let p5 = NativeEngineVideoFormat.DolbyVision(profile: 5, level: 6, rpuPresent: true, enhancementLayerPresent: false,
            baseLayerPresent: true, compatibilityID: 0, versionMajor: 1, versionMinor: 0)
        #expect([UInt8](p5.configurationRecord.prefix(5)) == [1, 0, 0x0A, 0x35, 0x00])
        #expect(p5.atomName == "dvcC" && p5.keepsDolbyVision)
        let p7 = NativeEngineVideoFormat.DolbyVision(profile: 7, level: 6, rpuPresent: true, enhancementLayerPresent: true,
            baseLayerPresent: true, compatibilityID: 6, versionMajor: 1, versionMinor: 0)
        #expect(!p7.keepsDolbyVision)
        let p10 = NativeEngineVideoFormat.DolbyVision(profile: 10, level: 1, rpuPresent: true, enhancementLayerPresent: false,
            baseLayerPresent: true, compatibilityID: 1, versionMajor: 1, versionMinor: 0)
        #expect(p10.atomName == "dvvC")
    }

    @Test func untaggedStandardDefinitionInfersBT601WithTheRightPrimaries() {
        var p = AVCodecParameters()
        p.height = 576; p.width = 720
        var c = NativeEngineVideoFormat.colour(p)
        #expect(c.matrix as String? == kCMFormatDescriptionYCbCrMatrix_ITU_R_601_4 as String)
        #expect(c.primaries as String? == kCMFormatDescriptionColorPrimaries_EBU_3213 as String)
        p.height = 480
        c = NativeEngineVideoFormat.colour(p)
        #expect(c.primaries as String? == kCMFormatDescriptionColorPrimaries_SMPTE_C as String)
        p.height = 1080; p.width = 1920
        c = NativeEngineVideoFormat.colour(p)
        #expect(c.matrix as String? == kCMFormatDescriptionYCbCrMatrix_ITU_R_709_2 as String)
        #expect(!c.fullRange)
        p.color_range = AVCOL_RANGE_JPEG
        #expect(NativeEngineVideoFormat.colour(p).fullRange)
    }

    @Test func masteringDisplayIsReorderedToGBRBigEndian() {
        var m = AVMasteringDisplayMetadata()
        func q(_ v: Int32, _ d: Int32 = 50_000) -> AVRational { AVRational(num: v, den: d) }
        m.display_primaries = ((q(35_400), q(14_600)), (q(8_500), q(39_850)), (q(6_550), q(2_300)))
        m.white_point = (q(15_635), q(16_450))
        m.max_luminance = AVRational(num: 1_000, den: 1)
        m.min_luminance = AVRational(num: 1, den: 10_000)
        m.has_primaries = 1; m.has_luminance = 1
        let data = withUnsafeBytes(of: &m) { Data($0) }
        let out = try! #require(NativeEngineVideoFormat.masteringDisplayColourVolume(data))
        let words = stride(from: 0, to: 16, by: 2).map { UInt16(out[$0]) << 8 | UInt16(out[$0 + 1]) }
        #expect(words == [8_500, 39_850, 6_550, 2_300, 35_400, 14_600, 15_635, 16_450])
        let maxL = out[16..<20].reduce(0) { $0 << 8 | UInt32($1) }, minL = out[20..<24].reduce(0) { $0 << 8 | UInt32($1) }
        #expect(maxL == 10_000_000 && minL == 1)
    }

    @Test func unsupportedCodecsFallToTheDecodePath() async throws {
        let input = try await NativeEngineFixtures.input("NativeMediaVP9SDR8Clock.mkv")
        let result = try await Task.detached {
            try input.withContext { context -> Bool in
                let streams = context.pointee.streams!
                let video = (0..<Int(context.pointee.nb_streams)).compactMap { streams[$0] }
                    .first { $0.pointee.codecpar.pointee.codec_type == AVMEDIA_TYPE_VIDEO }!
                return try NativeEngineVideoFormat.compressedDescription(for: video) == nil
            }
        }.value
        #expect(result)
    }
}

// MARK: - Audio decode matrix

@Suite("Native engine audio decode", .serialized)
struct NativeEngineAudioDecodeTests {
    struct Case: CustomStringConvertible, Sendable {
        let file: String; let codec: String; let channels: UInt32
        var description: String { "\(file) \(codec)" }
    }

    static let cases: [Case] = [
        .init(file: "NativeMediaSeekableAVC.mkv", codec: "aac", channels: 1),
        .init(file: "NativeHEAACMovie.mkv", codec: "aac", channels: 1),
        .init(file: "NativeHEAACv2Movie.mkv", codec: "aac", channels: 1),
        .init(file: "NativeMediaAC3.mkv", codec: "ac3", channels: 6),
        .init(file: "NativeMediaEAC3.mkv", codec: "eac3", channels: 6),
        .init(file: "NativeMediaMixedDTSClock.mkv", codec: "dts", channels: 6),
        .init(file: "NativeMediaALACStereo24_96k.mkv", codec: "alac", channels: 2),
        .init(file: "NativeMediaALACMono16_88k2.mkv", codec: "alac", channels: 1),
        .init(file: "NativeMediaOpusStereo20.mkv", codec: "opus", channels: 2),
        .init(file: "NativeMediaOpusSurround20.mkv", codec: "opus", channels: 6),
        .init(file: "NativeMediaMP1Stereo48.mkv", codec: "mp1", channels: 2),
        .init(file: "NativeMediaMP2Stereo44.mkv", codec: "mp2", channels: 2),
        .init(file: "NativeMediaMP3Stereo44.mkv", codec: "mp3", channels: 2),
        .init(file: "NativeMediaPCMLE8.mkv", codec: "pcm_u8", channels: 2),
        .init(file: "NativeMediaPCMLE16.mkv", codec: "pcm_s16le", channels: 2),
        .init(file: "NativeMediaPCMBE24.mkv", codec: "pcm_s24be", channels: 2),
        .init(file: "NativeMediaPCMLE32.mkv", codec: "pcm_s32le", channels: 2),
        .init(file: "NativeMediaPCMF32.mkv", codec: "pcm_f32le", channels: 2),
        .init(file: "NativeMediaPCMF64.mkv", codec: "pcm_f64le", channels: 2),
        .init(file: "NativeMediaDescribedFLAC.mkv", codec: "flac", channels: 2),
    ]

    @Test(arguments: cases)
    func decodesToFloatPCMWithTheSourceChannelCount(_ c: Case) async throws {
        let (pipeline, opened) = try await NativeEngineFixtures.pipeline(c.file)
        defer { pipeline.stop() }
        let track = try #require(opened.audioTracks.first { $0.index == opened.selectedAudio })
        #expect(track.codec == c.codec, "\(track.codec)")
        pipeline.start(at: 0)
        let got = await NativeEngineFixtures.wait(10) { pipeline.audio.level.count > 0 || pipeline.audio.level.ended }
        #expect(got)
        let sample = try #require(pipeline.audio.pop(), "no audio from \(c.file)")
        let format = try #require(CMSampleBufferGetFormatDescription(sample))
        let asbd = try #require(CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee)
        if c.codec == "eac3" {
            // E-AC-3 stays compressed so Atmos objects reach the system renderer.
            #expect(asbd.mFormatID == kAudioFormatEnhancedAC3)
        } else {
            #expect(asbd.mFormatID == kAudioFormatLinearPCM)
            #expect(asbd.mFormatFlags & kAudioFormatFlagIsFloat != 0)
            #expect(asbd.mBitsPerChannel == 32)
        }
        #expect(asbd.mChannelsPerFrame == c.channels)
        #expect(asbd.mSampleRate >= 8_000)
        #expect(CMSampleBufferGetPresentationTimeStamp(sample).isValid)
        #expect(CMSampleBufferGetNumSamples(sample) > 0)
    }

    @Test func trueHDAndDTSDecodeInTheMixedFile() async throws {
        let (probe, opened) = try await NativeEngineFixtures.pipeline("NativeMediaMixedAudioClock.mkv")
        probe.stop()
        for codec in ["truehd", "dts", "flac"] {
            let track = try #require(opened.audioTracks.first { $0.codec.lowercased().contains(codec) }, "\(codec)")
            let (pipeline, chosen) = try await NativeEngineFixtures.pipeline("NativeMediaMixedAudioClock.mkv", audio: track.index)
            #expect(chosen.selectedAudio == track.index)
            pipeline.start(at: 0)
            #expect(await NativeEngineFixtures.wait(10) { pipeline.audio.level.count > 0 }, "\(codec)")
            let sample = try #require(pipeline.audio.pop())
            let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(CMSampleBufferGetFormatDescription(sample)!)!.pointee
            #expect(asbd.mChannelsPerFrame == UInt32(track.channels), "\(codec)")
            pipeline.stop()
        }
    }

    @Test func sevenOneIsFoldedToFiveOneForTheRenderer() async throws {
        let (pipeline, opened) = try await NativeEngineFixtures.pipeline("NativeMedia71Silent.mkv")
        defer { pipeline.stop() }
        #expect(opened.audioTracks.first?.channels == 8, "the source is 7.1")
        pipeline.start(at: 0)
        #expect(await NativeEngineFixtures.wait(10) { pipeline.audio.level.count > 0 })
        let sample = try #require(pipeline.audio.pop())
        let description = try #require(CMSampleBufferGetFormatDescription(sample))
        let asbd = try #require(CMAudioFormatDescriptionGetStreamBasicDescription(description)).pointee
        #expect(asbd.mChannelsPerFrame == 6)
        var size = 0
        let layout = try #require(CMAudioFormatDescriptionGetChannelLayout(description, sizeOut: &size)).pointee
        #expect(layout.mChannelLayoutTag == kAudioChannelLayoutTag_MPEG_5_1_A, "standard 5.1: L R C LFE Ls Rs")
    }

    @Test func decodedFivePointOneIsTheStandardLayoutWhicheverMaskTheFileUses() {
        // DTS and AC-3 decode to 5.1(side); as a bitmap that named its
        // surrounds "surround direct" for the headset's spatial renderer.
        for mask: UInt64 in [0x3F, 0x60F] {
            let layout = NativeEngineAudioDecoder.pcmChannelLayout(channels: 6, mask: mask)
            #expect(layout.mChannelLayoutTag == kAudioChannelLayoutTag_MPEG_5_1_A && layout.mChannelBitmap.rawValue == 0)
        }
        #expect(NativeEngineAudioDecoder.pcmChannelLayout(channels: 2, mask: 0x3).mChannelLayoutTag == kAudioChannelLayoutTag_Stereo)
        // 6.0 (FL FR FC BC SL SR) is six channels too, but not 5.1.
        #expect(NativeEngineAudioDecoder.pcmChannelLayout(channels: 6, mask: 0x707).mChannelLayoutTag
                == kAudioChannelLayoutTag_UseChannelBitmap, "another six-channel layout keeps its own channels")
    }

    @Test @MainActor func normalSpeedPassesSoundThroughAndOnlyOtherSpeedsStretchIt() {
        // The pitch-preserving stretcher ran at 1× on 10.7 ms DTS buffers: static on the headset.
        #expect(NativeEnginePlayer.timePitchAlgorithm(forRate: 1) == .varispeed)
        #expect(NativeEnginePlayer.timePitchAlgorithm(forRate: 1.5) == .spectral)
        #expect(NativeEnginePlayer.timePitchAlgorithm(forRate: 0.5) == .spectral)
        let player = NativeEnginePlayer(muted: true)
        defer { player.close() }
        #expect(player.audioRenderer.audioTimePitchAlgorithm == .varispeed)
        #expect(player.audioRenderer.allowedAudioSpatializationFormats == .monoStereoAndMultichannel)
        player.setRate(1.25)
        #expect(player.audioRenderer.audioTimePitchAlgorithm == .spectral)
        player.setRate(1)
        #expect(player.audioRenderer.audioTimePitchAlgorithm == .varispeed)
    }

    @Test func surroundChannelBitmapsMatchFFmpegOrder() {
        // 5.1: FL FR FC LFE BL BR
        let fiveOne = NativeEngineAudioDecoder.channelLayout(channels: 6, mask: 0x3F)
        #expect(fiveOne.mChannelLayoutTag == kAudioChannelLayoutTag_UseChannelBitmap)
        #expect(fiveOne.mChannelBitmap == [.bit_Left, .bit_Right, .bit_Center, .bit_LFEScreen, .bit_LeftSurround, .bit_RightSurround])
        // 5.1(side): FL FR FC LFE SL SR
        let side = NativeEngineAudioDecoder.channelLayout(channels: 6, mask: 0x60F)
        #expect(side.mChannelBitmap == [.bit_Left, .bit_Right, .bit_Center, .bit_LFEScreen,
                                        .bit_LeftSurroundDirect, .bit_RightSurroundDirect])
        // 7.1: FL FR FC LFE BL BR SL SR
        let sevenOne = NativeEngineAudioDecoder.channelLayout(channels: 8, mask: 0x63F)
        #expect(sevenOne.mChannelBitmap.rawValue == 0x63F)
        #expect(NativeEngineAudioDecoder.channelLayout(channels: 2, mask: 0x3).mChannelLayoutTag == kAudioChannelLayoutTag_Stereo)
        // A mask that disagrees with the count can't be trusted.
        let odd = NativeEngineAudioDecoder.channelLayout(channels: 4, mask: 0x3)
        #expect(odd.mChannelLayoutTag == kAudioChannelLayoutTag_DiscreteInOrder | 4)
    }
}

// MARK: - Seeking

@Suite("Native engine seeking", .serialized)
struct NativeEngineSeekTests {
    @Test func framesBeforeTheTargetAreDecodedButNotShownAndAudioStartsOnTheTarget() async throws {
        let (pipeline, opened) = try await NativeEngineFixtures.pipeline("NativeMediaSeekableAVC.mkv")
        defer { pipeline.stop() }
        let duration = try #require(opened.duration)
        let target = min(2.5, duration / 2)
        pipeline.start(at: 0)
        _ = await NativeEngineFixtures.wait(5) { pipeline.video.level.count > 0 }
        pipeline.seek(to: target)
        #expect(await NativeEngineFixtures.wait(10) { pipeline.video.level.count > 10 && pipeline.audio.level.count > 0 })

        var shownBefore = 0, hiddenAfter = 0, firstShown: Double?
        for _ in 0..<pipeline.video.level.count {
            guard let sample = pipeline.video.pop() else { break }
            let pts = CMSampleBufferGetPresentationTimeStamp(sample).seconds
            let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[CFString: Any]]
            let hidden = attachments?.first?[kCMSampleAttachmentKey_DoNotDisplay] as? Bool == true
            if pts < target - 0.001, !hidden { shownBefore += 1 }
            if pts >= target, hidden { hiddenAfter += 1 }
            if !hidden { firstShown = min(firstShown ?? pts, pts) }
        }
        #expect(shownBefore == 0)
        #expect(hiddenAfter == 0)
        let shown = try #require(firstShown)
        #expect(shown >= target && shown < target + 0.2)

        let audio = try #require(pipeline.audio.pop())
        let start = CMSampleBufferGetPresentationTimeStamp(audio).seconds
        // Within one sample at the track's rate.
        let rate = CMAudioFormatDescriptionGetStreamBasicDescription(CMSampleBufferGetFormatDescription(audio)!)!.pointee.mSampleRate
        #expect(abs(start - target) <= 1.0 / rate + 1e-6, "audio starts at \(start), target \(target)")
    }

    @Test func seekingPastTheEndEndsCleanly() async throws {
        let (pipeline, opened) = try await NativeEngineFixtures.pipeline("NativeMediaSeekableAVC.mkv")
        defer { pipeline.stop() }
        pipeline.start(at: 0)
        pipeline.seek(to: (opened.duration ?? 10) + 60)
        #expect(await NativeEngineFixtures.wait(10) { pipeline.video.level.ended && pipeline.audio.level.ended })
    }

    @Test func rapidRepeatedSeeksOnlyDeliverTheLastTarget() async throws {
        let (pipeline, opened) = try await NativeEngineFixtures.pipeline("NativeMediaSeekableAVC.mkv")
        defer { pipeline.stop() }
        let duration = try #require(opened.duration)
        pipeline.start(at: 0)
        for step in 0..<20 { pipeline.seek(to: duration * Double(step % 7) / 8) }
        let final = duration * 0.75
        pipeline.seek(to: final)
        #expect(await NativeEngineFixtures.wait(10) { pipeline.audio.level.count > 0 })
        let audio = try #require(pipeline.audio.pop())
        #expect(abs(CMSampleBufferGetPresentationTimeStamp(audio).seconds - final) < 0.05)
    }
}

// MARK: - Playback (muted)

@MainActor
@Suite("Native engine playback", .serialized)
struct NativeEnginePlaybackTests {
    @Test func playsH264AndAACOnOneClock() async throws {
        let player = NativeEnginePlayer(muted: true)
        defer { player.close() }
        await player.open(try await NativeEngineFixtures.input("NativeMediaTwoEpisodes.mkv"))
        #expect(await NativeEngineFixtures.wait(10) { player.state == .playing }, "state \(player.state)")
        let start = player.currentTime
        try await Task.sleep(for: .seconds(1.5))
        let advanced = player.currentTime - start
        #expect(advanced > 1.0 && advanced < 2.2, "advanced \(advanced)")
        #expect(player.enqueuedVideoFrames > 0 && player.enqueuedAudioBuffers > 0, "\(player.diagnostics)")
        #expect(player.videoRenderer.status != .failed && player.audioRenderer.status != .failed)
    }

    @Test func doubleSpeedRunsTheClockTwiceAsFast() async throws {
        let player = NativeEnginePlayer(muted: true)
        defer { player.close() }
        await player.open(try await NativeEngineFixtures.input("NativeMediaTwoEpisodes.mkv"))
        #expect(await NativeEngineFixtures.wait(10) { player.state == .playing })
        player.setRate(2)
        let start = player.currentTime
        try await Task.sleep(for: .seconds(1))
        let advanced = player.currentTime - start
        #expect(advanced > 1.6 && advanced < 2.4, "advanced \(advanced)")
    }

    @Test func pauseHoldsTheClockAndPlayResumes() async throws {
        let player = NativeEnginePlayer(muted: true)
        defer { player.close() }
        await player.open(try await NativeEngineFixtures.input("NativeMediaTwoEpisodes.mkv"))
        #expect(await NativeEngineFixtures.wait(10) { player.state == .playing })
        player.pause()
        let held = player.currentTime
        try await Task.sleep(for: .seconds(0.6))
        #expect(abs(player.currentTime - held) < 0.06)
        player.play()
        try await Task.sleep(for: .seconds(0.6))
        #expect(player.state == .playing && player.currentTime > held + 0.3)
    }

    @Test func seekLandsOnTheTargetAndKeepsPlaying() async throws {
        let player = NativeEnginePlayer(muted: true)
        defer { player.close() }
        await player.open(try await NativeEngineFixtures.input("NativeMediaTwoEpisodes.mkv"))
        #expect(await NativeEngineFixtures.wait(10) { player.state == .playing })
        let target = (player.duration ?? 6) / 2
        player.seek(to: target)
        #expect(player.state == .buffering && abs(player.currentTime - target) < 0.001)
        #expect(await NativeEngineFixtures.wait(10) { player.state == .playing })
        try await Task.sleep(for: .seconds(0.3))
        #expect(player.currentTime >= target && player.currentTime < target + 0.8, "time \(player.currentTime)")
    }

    @Test func playsToTheEndAndReportsEnded() async throws {
        let player = NativeEnginePlayer(muted: true)
        defer { player.close() }
        await player.open(try await NativeEngineFixtures.input("NativeMediaTwoEpisodes.mkv"))
        #expect(await NativeEngineFixtures.wait(10) { player.state == .playing })
        let duration = try #require(player.duration)
        player.seek(to: max(0, duration - 1))
        #expect(await NativeEngineFixtures.wait(8) { player.state == .ended }, "\(player.diagnostics)")
        #expect(abs(player.currentTime - duration) < 0.3)
        // F32: Play that comes late does not start the film over; a jump and Play do.
        player.play()
        #expect(await !NativeEngineFixtures.wait(1) { player.state != .ended }, "\(player.diagnostics)")
        #expect(abs(player.currentTime - duration) < 0.3)
        player.seek(to: 0)
        player.play()
        #expect(await NativeEngineFixtures.wait(8) { player.state == .playing }, "\(player.diagnostics)")
        #expect(player.currentTime < duration / 2)
    }

    @Test func switchingAudioTracksKeepsThePosition() async throws {
        let player = NativeEnginePlayer(muted: true)
        defer { player.close() }
        await player.open(try await NativeEngineFixtures.input("NativeSeekTracks.mkv"))
        #expect(await NativeEngineFixtures.wait(10) { player.state == .playing })
        try await Task.sleep(for: .seconds(0.5))
        let before = player.currentTime
        let truehd = try #require(player.info?.audioTracks.first { $0.codec.lowercased().contains("truehd") })
        player.selectAudioTrack(truehd.index)
        #expect(await NativeEngineFixtures.wait(10) { player.state == .playing })
        #expect(player.info?.selectedAudio == truehd.index)
        #expect(abs(player.currentTime - before) < 0.6, "before \(before) after \(player.currentTime)")
    }

    @Test func hdrHEVCPlaysThroughTheSystemDecoder() async throws {
        let player = NativeEnginePlayer(muted: true)
        defer { player.close() }
        await player.open(try await NativeEngineFixtures.input("NativeSeekHDR10.mkv"))
        #expect(await NativeEngineFixtures.wait(10) { player.state == .playing }, "state \(player.state)")
        try await Task.sleep(for: .seconds(1))
        #expect(player.videoRenderer.status != .failed, "\(String(describing: player.videoRenderer.error))")
    }

    struct DecodedCase: CustomStringConvertible, Sendable {
        let file: String; let hardware: Bool
        var description: String { file }
    }

    static let decodedCases: [DecodedCase] = [
        .init(file: "NativeSeekVP9SDR.mkv", hardware: true),
        .init(file: "NativeSeekVP9HDR10Clock.mkv", hardware: true),
        .init(file: "NativeSeekAnamorphicVP9Clock.mkv", hardware: true),
        .init(file: "NativeMediaAV1SDR8Clock.mkv", hardware: false),
        .init(file: "NativeMediaAV1HDR10Clock.mkv", hardware: false),
        .init(file: "NativeSeekMPEG2Clock.mkv", hardware: true),
        .init(file: "NativeMediaMPEG4VisualAdvanced.mkv", hardware: true),
        .init(file: "NativeSeekWebMVP8Clock.webm", hardware: false),
        .init(file: "NativeSeekVP9SDR.webm", hardware: true),
    ]

    @Test(arguments: decodedCases)
    func decodedVideoPlaysWithTaggedPictures(_ c: DecodedCase) async throws {
        let player = NativeEnginePlayer(muted: true)
        defer { player.close() }
        await player.open(try await NativeEngineFixtures.input(c.file))
        #expect(await NativeEngineFixtures.wait(15) { player.state == .playing }, "\(c.file): \(player.diagnostics)")
        #expect(player.info?.decodesVideo == true)
        let start = player.currentTime
        try await Task.sleep(for: .seconds(1))
        #expect(player.currentTime > start + 0.6, "\(c.file): \(player.diagnostics)")
        #expect(player.enqueuedVideoFrames > 10, "\(c.file): \(player.diagnostics)")
        #expect(player.videoRenderer.status != .failed, "\(c.file): \(String(describing: player.videoRenderer.error))")
    }

    @Test func decodedPicturesCarryHDRAndColourAttachments() async throws {
        let (pipeline, opened) = try await NativeEngineFixtures.pipeline("NativeMediaVP9HDR10Clock.mkv")
        defer { pipeline.stop() }
        #expect(opened.decodesVideo)
        pipeline.start(at: 0)
        #expect(await NativeEngineFixtures.wait(10) { pipeline.video.level.count > 0 })
        let sample = try #require(pipeline.video.pop())
        let image = try #require(CMSampleBufferGetImageBuffer(sample))
        func value(_ key: CFString) -> String? { CVBufferCopyAttachment(image, key, nil) as? String }
        #expect(value(kCVImageBufferTransferFunctionKey) == kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ as String)
        #expect(value(kCVImageBufferColorPrimariesKey) == kCVImageBufferColorPrimaries_ITU_R_2020 as String)
        #expect(value(kCVImageBufferYCbCrMatrixKey) == kCVImageBufferYCbCrMatrix_ITU_R_2020 as String)
        let format = CVPixelBufferGetPixelFormatType(image)
        #expect(format == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange || format == kCVPixelFormatType_420YpCbCr10BiPlanarFullRange,
                "10-bit source must stay 10-bit, got \(format)")
    }

    @Test func decodedSeekShowsNoPictureBeforeTheTarget() async throws {
        let (pipeline, opened) = try await NativeEngineFixtures.pipeline("NativeMediaVP9SDR8Clock.mkv")
        defer { pipeline.stop() }
        let target = (opened.duration ?? 4) / 2
        pipeline.start(at: 0)
        _ = await NativeEngineFixtures.wait(5) { pipeline.video.level.count > 0 }
        pipeline.seek(to: target)
        #expect(await NativeEngineFixtures.wait(10) { pipeline.video.level.count > 0 })
        let first = try #require(pipeline.video.pop())
        let pts = CMSampleBufferGetPresentationTimeStamp(first).seconds
        #expect(pts >= target - 0.001 && pts < target + 0.1, "first picture \(pts) target \(target)")
    }

    @Test func closingWhileOpeningLeavesNothingRunning() async throws {
        let player = NativeEnginePlayer(muted: true)
        let input = try await NativeEngineFixtures.input("NativeMediaTwoEpisodes.mkv")
        let opening = Task { await player.open(input) }
        player.close()
        await opening.value
        player.close()
        #expect(player.state == .idle)
    }
}

// MARK: - Streaming over HTTP (local fixture server, muted)

@MainActor
@Suite("Native engine streaming", .serialized)
struct NativeEngineStreamingTests {
    private func serve(_ name: String, delay: TimeInterval = 0, failAt: Int? = nil, deadFrom: Int? = nil) throws
        -> (NativeMediaRangeFixtureServer, StreamInfo) {
        let data = try Data(contentsOf: NativeEngineFixtures.url(name))
        let origin = try NativeMediaRangeFixtureServer(media: data, unavailableRequest: failAt, deadFromRequest: deadFrom,
                                                       rangeResponseDelay: delay)
        let address = try origin.start()
        // No extension on the URL, like a debrid CDN link; the file name decides.
        let stream = Fixtures.stream(url: address.absoluteString, codec: .h265, fileName: name)
            .markingTrustedConfiguredServerURL()
        return (origin, stream)
    }

    private func open(_ stream: StreamInfo) async throws -> NativeMediaInput {
        try await Task.detached { try NativeEngineSource.open(stream) }.value
    }

    @Test func containerComesFromTheProviderFileName() {
        let mkv = Fixtures.stream(url: "https://cdn.example.com/dl/abc123", codec: .h265, fileName: "Movie.2024.2160p.mkv")
        #expect(NativeEngineSource.container(for: mkv) == .matroska)
        let mp4 = Fixtures.stream(url: "https://cdn.example.com/dl/abc123", codec: .h264, fileName: "Show.S01E01.mp4")
        #expect(NativeEngineSource.container(for: mp4) == .isoBaseMedia)
        let unknown = Fixtures.stream(url: "https://cdn.example.com/dl/abc123", codec: .h264, fileName: "noextension")
        #expect(NativeEngineSource.container(for: unknown) == nil)
    }

    @Test func plays4KHDR10OverHTTPWithASlowOrigin() async throws {
        let (origin, stream) = try serve("NativeSeekHDR10.mkv", delay: 0.05)
        defer { origin.stop() }
        let player = NativeEnginePlayer(muted: true)
        defer { player.close() }
        await player.open(try await open(stream))
        #expect(await NativeEngineFixtures.wait(20) { player.state == .playing }, "\(player.diagnostics)")
        #expect(player.info?.transfer == kCMFormatDescriptionTransferFunction_SMPTE_ST_2084_PQ as String)
        let start = player.currentTime
        try await Task.sleep(for: .seconds(1))
        #expect(player.currentTime > start + 0.5, "\(player.diagnostics)")
        let target = (player.duration ?? 4) * 0.6
        player.seek(to: target)
        #expect(await NativeEngineFixtures.wait(20) { player.state == .playing }, "\(player.diagnostics)")
        #expect(player.currentTime >= target - 0.01)
    }

    @Test func probesTheContainerWhenTheNameHasNoExtension() async throws {
        let data = try Data(contentsOf: NativeEngineFixtures.url("NativeMediaRotated.mp4"))
        let origin = try NativeMediaRangeFixtureServer(media: data)
        defer { origin.stop() }
        let address = try origin.start()
        let stream = Fixtures.stream(url: address.absoluteString, codec: .h265, fileName: "noextension")
            .markingTrustedConfiguredServerURL()
        let player = NativeEnginePlayer(muted: true)
        defer { player.close() }
        await player.open(try await open(stream))
        #expect(await NativeEngineFixtures.wait(15) { player.state == .playing }, "\(player.diagnostics)")
    }

    @Test func aLinkThatDiesMidPlayFailsInsteadOfHanging() async throws {
        // Every request from the sixth on fails, so the link stays dead however the reader retries.
        let (origin, stream) = try serve("NativeStallVideo.mkv", deadFrom: 6)
        defer { origin.stop() }
        let player = NativeEnginePlayer(muted: true)
        player.noProgressTimeout = 6
        defer { player.close() }
        let input = try await Task.detached { try NativeEngineSource.open(stream, networkChunkBytes: 16_384) }.value
        await player.open(input, autoplay: true, limits: .init(videoBytes: 256 * 1_024, audioSeconds: 1, hardBytes: 1_024 * 1_024))
        // The claim is "fails instead of hanging", not a latency target: when the
        // failed request lands varies with how much was already buffered, and
        // everything that was read plays out before the stall.
        let settled = await NativeEngineFixtures.wait(100) {
            if case .failed = player.state { return true }
            return player.state == .ended
        }
        #expect(settled, "\(player.diagnostics)")
    }
}

// MARK: - Embedded subtitles

@Suite("Native engine subtitles", .serialized)
struct NativeEngineSubtitleTests {
    private func readAll(_ name: String) async throws -> NativeEnginePipeline.Opened {
        let (pipeline, opened) = try await NativeEngineFixtures.pipeline(name)
        defer { pipeline.stop() }
        pipeline.start(at: 0)
        _ = await NativeEngineFixtures.wait(15) { pipeline.video.level.ended || opened.subtitles.allSatisfy { $0.count > 2 } }
        // Let the demuxer reach the end of these short files.
        _ = await NativeEngineFixtures.wait(5) {
            _ = pipeline.video.pop(); _ = pipeline.audio.pop()
            return pipeline.video.level.ended
        }
        return opened
    }

    @Test func srtCuesAreReadWithTheirTimes() async throws {
        let opened = try await readAll("NativeMediaNamedCaptions.mkv")
        #expect(opened.subtitles.count == 2)
        let track = try #require(opened.subtitles.first)
        #expect(track.codec == "subrip" && !track.isBitmap)
        #expect(track.count > 0)
        let cue = try #require((0..<600).lazy.map { Double($0) / 10 }.compactMap { track.cues(at: $0).first }.first)
        #expect(cue.text?.isEmpty == false && cue.end > cue.start)
    }

    @Test func assDialogueLosesOverrideTagsAndKeepsLineBreaks() {
        let text = NativeEngineSubtitleDecoder.plainText(fromASS: #"0,0,Default,,0,0,0,,{\an8\i1}Hello,\Nworld{\i0}"#)
        #expect(text == "Hello,\nworld")
        #expect(NativeEngineSubtitleDecoder.plainText(fromASS: "0,0,Default,,0,0,0,,A\\hB") == "A\u{00A0}B")
    }

    @Test func assTrackDecodesDialogue() async throws {
        let opened = try await readAll("NativeMediaASSDialogueClock.mkv")
        let ass = try #require(opened.subtitles.first { $0.codec == "ass" })
        #expect(ass.count > 0)
    }

    @Test func pgsBitmapsArePositionedOnTheirCanvasAndEndAtTheClearingSet() async throws {
        let opened = try await readAll("PGSRec709.mkv")
        let pgs = try #require(opened.subtitles.first { $0.isBitmap })
        #expect(pgs.count > 0)
        let cue = try #require((0..<600).lazy.map { Double($0) / 10 }.compactMap { pgs.cues(at: $0).first }.first)
        #expect(cue.image != nil && cue.canvas == CGSize(width: 1_920, height: 1_080))
        let frame = try #require(cue.frame)
        #expect(frame.maxX <= 1_920 && frame.maxY <= 1_080 && frame.width > 0)
        #expect(cue.end.isFinite && cue.end > cue.start, "end \(cue.end)")
    }
}

// MARK: - Calibration controls

@MainActor
@Suite("Native engine calibration controls", .serialized)
struct NativeEngineCalibrationControlTests {
    @Test func audioDelayIsBoundedAndKeepsPlaying() async throws {
        let player = NativeEnginePlayer(muted: true)
        defer { player.close() }
        await player.open(try await NativeEngineFixtures.input("NativeMediaTwoEpisodes.mkv"))
        #expect(await NativeEngineFixtures.wait(10) { player.state == .playing })
        #expect(player.setAudioDelay(2.5) == false)
        #expect(player.setAudioDelay(-.infinity) == false)
        #expect(player.setAudioDelay(0.120))
        #expect(await NativeEngineFixtures.wait(10) { player.state == .playing })
        #expect(player.audioDelay == 0.120)
        // Changing the delay refills from the same position rather than jumping.
        #expect(player.currentTime < (player.duration ?? 12))
    }

    @Test func audioOffsetMovesPresentationTimeExactly() async throws {
        let (pipeline, _) = try await NativeEngineFixtures.pipeline("NativeMediaSeekableAVC.mkv")
        defer { pipeline.stop() }
        pipeline.start(at: 0)
        #expect(await NativeEngineFixtures.wait(10) { pipeline.audio.level.count > 0 })
        let source = try #require(pipeline.audio.pop())
        let offset = NativeEnginePlayer.AudioOffset()
        #expect(offset.apply(to: source) === source)
        for delay in [0.120, -0.085] {
            offset.seconds = delay
            let shifted = offset.apply(to: source)
            let moved = CMSampleBufferGetPresentationTimeStamp(shifted).seconds - CMSampleBufferGetPresentationTimeStamp(source).seconds
            #expect(abs(moved - delay) < 1.0 / 48_000, "moved \(moved) for \(delay)")
            #expect(CMSampleBufferGetNumSamples(shifted) == CMSampleBufferGetNumSamples(source))
        }
    }

    @Test func authoredChaptersAreRead() async throws {
        let (pipeline, opened) = try await NativeEngineFixtures.pipeline("NativeMediaAuthoredChapters.mkv")
        pipeline.stop()
        #expect(opened.chapters.count >= 2)
        #expect(opened.chapters.map(\.startTime) == opened.chapters.map(\.startTime).sorted())
    }

    @Test func anamorphicPixelAspectIsReported() async throws {
        let (pipeline, opened) = try await NativeEngineFixtures.pipeline("NativeMediaAnamorphicVP9Clock.mkv")
        pipeline.stop()
        let aspect = try #require(opened.pixelAspect)
        #expect(aspect != 1)
        let shown = Double(opened.width) * aspect / Double(opened.height)
        #expect(abs(shown - 16.0 / 9.0) < 0.02 || abs(shown - 4.0 / 3.0) < 0.02, "display aspect \(shown)")
    }
}

// MARK: - Paused seeking (window picture)

@MainActor
@Suite("Native engine paused picture", .serialized)
struct NativeEnginePausedPictureTests {
    /// Displayed-picture queries only answer for a layer that's on screen.
    private func mount(_ player: NativeEnginePlayer) throws -> NativeEngineVideoView {
        let window = try VPSessionFixture.requireDisplayWindow()
        let view = NativeEngineVideoView(frame: CGRect(x: 0, y: 0, width: 320, height: 180))
        view.attach(player.displayLayer)
        window.addSubview(view)
        view.layoutIfNeeded()
        return view
    }

    @Test func aPausedOpenShowsTheStartPictureAndAPausedSeekReplacesIt() async throws {
        let player = NativeEnginePlayer(muted: true)
        let view = try mount(player)
        defer { player.close(); view.removeFromSuperview() }
        await player.open(try await NativeEngineFixtures.input("NativeMediaTwoEpisodes.mkv"), at: 1, autoplay: false)
        #expect(await NativeEngineFixtures.wait(10) { player.state == .paused }, "\(player.diagnostics)")
        #expect(await NativeEngineFixtures.wait(5) { player.videoRenderer.displayedPixelBuffer() != nil },
                "no picture while paused: \(player.diagnostics)")
        let before = player.videoRenderer.displayedPixelBuffer()
        player.seek(to: (player.duration ?? 6) * 0.7)
        #expect(await NativeEngineFixtures.wait(10) { player.state == .paused })
        #expect(await NativeEngineFixtures.wait(5) {
            guard let now = player.videoRenderer.displayedPixelBuffer() else { return false }
            return DisplayedPictureProbe.changed(from: before, to: now)
        }, "picture didn't change after a paused seek")
        let held = player.currentTime
        try await Task.sleep(for: .seconds(0.4))
        #expect(player.currentTime == held && player.state == .paused)
    }
}

// MARK: - Interlaced sources

@MainActor
@Suite("Native engine deinterlacing", .serialized)
struct NativeEngineDeinterlaceTests {
    @Test(arguments: ["NativeMediaInterlacedMPEG2.mkv", "NativeMediaInterlacedH264.mkv"])
    func interlacedSourcesPlayAsOnePicturePerField(_ name: String) async throws {
        let (pipeline, opened) = try await NativeEngineFixtures.pipeline(name)
        defer { pipeline.stop() }
        #expect(opened.decodesVideo, "interlaced must take the deinterlacing path")
        pipeline.start(at: 0)
        #expect(await NativeEngineFixtures.wait(15) { pipeline.video.level.count >= 8 })
        var times: [Double] = []
        while times.count < 8, let sample = pipeline.video.pop() {
            times.append(CMSampleBufferGetPresentationTimeStamp(sample).seconds)
            let image = try #require(CMSampleBufferGetImageBuffer(sample))
            #expect(CVBufferCopyAttachment(image, kCVImageBufferFieldCountKey, nil) as? Int == 1)
        }
        // 25i in, 50 pictures per second out: 20 ms apart.
        let steps = zip(times.dropFirst(), times).map { $0 - $1 }
        #expect(steps.allSatisfy { abs($0 - 0.02) < 0.002 }, "steps \(steps)")
    }

    @Test func progressiveSourcesKeepTheCompressedPath() async throws {
        let (pipeline, opened) = try await NativeEngineFixtures.pipeline("NativeMediaSeekableAVC.mkv")
        pipeline.stop()
        #expect(!opened.decodesVideo)
    }
}

// MARK: - E-AC-3 passthrough (Atmos)

@MainActor
@Suite("Native engine E-AC-3 passthrough", .serialized)
struct NativeEngineEAC3Tests {
    @Test func syncframesGroupIndependentWithDependentSubstreams() {
        // Two independent 6-block frames, the second followed by a dependent substream.
        func frame(type: UInt8, words: Int) -> [UInt8] {
            var bytes = [UInt8](repeating: 0, count: (words + 1) * 2)
            bytes[0] = 0x0B; bytes[1] = 0x77
            bytes[2] = (type << 6) | UInt8((words >> 8) & 0x07)
            bytes[3] = UInt8(words & 0xFF)
            bytes[4] = (0 << 6) | (3 << 4) // 48 kHz, 6 blocks
            return bytes
        }
        let data = frame(type: 0, words: 99) + frame(type: 0, words: 99) + frame(type: 1, words: 49)
        let units = data.withUnsafeBufferPointer { NativeEngineEAC3Passthrough.accessUnits($0) }
        #expect(units == [.init(offset: 0, length: 200, samples: 1_536), .init(offset: 200, length: 300, samples: 1_536)])
    }

    /// Real E-AC-3 is decode-only: exercise the same rebuild as a renderer
    /// rejection, without handing the original or the decoded audio to a player.
    @Test func eac3CanFallBackToDecodedAudioAtThePlayhead() async throws {
        let (pipeline, _) = try await NativeEngineFixtures.pipeline("NativeMediaEAC3.mkv")
        defer { pipeline.stop() }
        pipeline.start(at: 0)
        try #require(await NativeEngineFixtures.wait(5) { pipeline.audio.level.count > 0 })
        try #require(pipeline.usesPassthrough)
        pipeline.disablePassthrough(resumingAt: 2)
        try #require(await NativeEngineFixtures.wait(5) { pipeline.audio.level.count > 0 })
        let sample = try #require(pipeline.audio.pop())
        let format = try #require(CMSampleBufferGetFormatDescription(sample))
        #expect(CMFormatDescriptionGetMediaSubType(format) == kAudioFormatLinearPCM)
        #expect(abs(CMSampleBufferGetPresentationTimeStamp(sample).seconds - 2) < 0.01)
        #expect(!pipeline.usesPassthrough)
    }

    @Test func seekingTrimsTheStraddlingFrame() async throws {
        let (pipeline, opened) = try await NativeEngineFixtures.pipeline("NativeMediaEAC3.mkv")
        defer { pipeline.stop() }
        let target = (opened.duration ?? 4) / 2 + 0.013
        pipeline.start(at: 0)
        pipeline.seek(to: target)
        #expect(await NativeEngineFixtures.wait(10) { pipeline.audio.level.count > 0 })
        let first = try #require(pipeline.audio.pop())
        let pts = CMSampleBufferGetPresentationTimeStamp(first).seconds
        if pipeline.usesPassthrough {
            let trim = CMGetAttachment(first, key: kCMSampleBufferAttachmentKey_TrimDurationAtStart, attachmentModeOut: nil)
                .flatMap { CMTimeMakeFromDictionary(($0 as! CFDictionary)) }?.seconds ?? 0
            #expect(abs(pts + trim - target) < 1.0 / 48_000 + 1e-6, "pts \(pts) trim \(trim) target \(target)")
        } else {
            #expect(abs(pts - target) < 1.0 / 48_000 + 1e-6)
        }
    }
}

// MARK: - Matroska without a seek index

@MainActor
@Suite("Native engine cue-less Matroska", .serialized)
struct NativeEngineCuelessTests {
    @Test func aFileWithoutCuesStillSeeksToTheTarget() async throws {
        let url = try NativeEngineFixtures.url("NativeSeekNoCues.mkv")
        let stream = StreamInfo.nativeLocal(url)
        let input = try await Task.detached { try NativeEngineSource.open(stream) }.value
        let player = NativeEnginePlayer(muted: true)
        defer { player.close() }
        await player.open(input)
        #expect(await NativeEngineFixtures.wait(10) { player.state == .playing }, "\(player.diagnostics)")
        let target = (player.duration ?? 12) * 0.75
        player.seek(to: target)
        #expect(await NativeEngineFixtures.wait(10) { player.state == .playing }, "\(player.diagnostics)")
        try await Task.sleep(for: .seconds(0.3))
        #expect(player.currentTime >= target && player.currentTime < target + 0.8, "\(player.diagnostics)")
    }

    @Test func theMissingIndexIsRebuiltFromClusters() async throws {
        let url = try NativeEngineFixtures.url("NativeSeekNoCues.mkv")
        let catalog = try await Task.detached {
            try NativeMatroskaCueCatalog.read(from: NativeMediaFileReader(url: url, representationPin: .init()))
        }.value
        #expect(catalog.indexOrigin != .authored)
        #expect(!catalog.cues.isEmpty)
    }

    @Test func aCuelessFileSeeksOverHTTP() async throws {
        let data = try Data(contentsOf: NativeEngineFixtures.url("NativeSeekNoCues.mkv"))
        let origin = try NativeMediaRangeFixtureServer(media: data)
        defer { origin.stop() }
        let address = try origin.start()
        let stream = Fixtures.stream(url: address.absoluteString, codec: .h264, fileName: "NoCues.mkv")
            .markingTrustedConfiguredServerURL()
        let input = try await Task.detached { try NativeEngineSource.open(stream) }.value
        let player = NativeEnginePlayer(muted: true)
        defer { player.close() }
        await player.open(input)
        #expect(await NativeEngineFixtures.wait(15) { player.state == .playing }, "\(player.diagnostics)")
        let target = (player.duration ?? 12) * 0.6
        player.seek(to: target)
        #expect(await NativeEngineFixtures.wait(15) { player.state == .playing }, "\(player.diagnostics)")
        #expect(player.currentTime >= target - 0.01)
    }
}

// MARK: - Authored sections (one episode of a combined file)

@MainActor
@Suite("Native engine authored sections", .serialized)
struct NativeEngineAuthoredSectionTests {
    /// A sample with timing only; the limit reads nothing else.
    private func sample(pts: Double, dts: Double? = nil, duration: Double = 1.0 / 24) throws -> CMSampleBuffer {
        var timing = CMSampleTimingInfo(duration: CMTime(seconds: duration, preferredTimescale: 48_000),
                                        presentationTimeStamp: CMTime(seconds: pts, preferredTimescale: 90_000),
                                        decodeTimeStamp: dts.map { CMTime(seconds: $0, preferredTimescale: 90_000) } ?? .invalid)
        var buffer: CMSampleBuffer?
        let status = CMSampleBufferCreate(allocator: kCFAllocatorDefault, dataBuffer: nil, dataReady: true,
                                          makeDataReadyCallback: nil, refcon: nil, formatDescription: nil,
                                          sampleCount: 1, sampleTimingEntryCount: 1, sampleTimingArray: &timing,
                                          sampleSizeEntryCount: 0, sampleSizeArray: nil, sampleBufferOut: &buffer)
        #expect(status == noErr)
        return try #require(buffer)
    }

    private func hidden(_ sample: CMSampleBuffer) -> Bool {
        guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false),
              CFArrayGetCount(attachments) > 0 else { return false }
        let dictionary = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFDictionary.self) as NSDictionary
        return dictionary[kCMSampleAttachmentKey_DoNotDisplay as String] as? Bool == true
    }

    @Test func framesShownAfterTheEndAreDecodedButHiddenUntilDecodeOrderPassesIt() throws {
        let limit = NativeEnginePlayer.PresentationLimit()
        limit.set(5)
        let before = try sample(pts: 4.9, dts: 4.8)
        #expect(limit.admitVideo(before) && !hidden(before))
        // A reference frame shown after the end but decoded before it (B-frame reordering).
        let reference = try sample(pts: 5.1, dts: 4.9)
        #expect(limit.admitVideo(reference) && hidden(reference))
        #expect(!limit.videoReached)
        let past = try sample(pts: 5.2, dts: 5.0)
        #expect(!limit.admitVideo(past))
        #expect(limit.videoReached)
        limit.resetReached()
        #expect(!limit.videoReached && limit.end == 5)
        limit.set(nil)
        #expect(limit.admitVideo(try sample(pts: 9, dts: 9)))
    }

    @Test func soundStopsAtTheEndAndACrossingBufferIsTrimmed() throws {
        let limit = NativeEnginePlayer.PresentationLimit()
        limit.set(5)
        #expect(limit.admitAudio(try sample(pts: 4.0, duration: 0.5)) != nil)
        #expect(!limit.audioReached)
        let crossing = try #require(limit.admitAudio(try sample(pts: 4.9, duration: 0.2)))
        let trim = try #require(CMGetAttachment(crossing, key: kCMSampleBufferAttachmentKey_TrimDurationAtEnd,
                                                attachmentModeOut: nil) as? NSDictionary)
        let trimmed = CMTimeMakeFromDictionary(trim as CFDictionary).seconds
        #expect(abs(trimmed - 0.1) < 0.001, "\(trimmed)")
        #expect(limit.audioReached)
        limit.resetReached()
        #expect(limit.admitAudio(try sample(pts: 5.0, duration: 0.02)) == nil)
    }

    @Test func playbackEndsAtThePresentationEndLongBeforeTheFileDoes() async throws {
        let input = try await NativeEngineFixtures.input("NativeMediaTwoEpisodes.mkv")
        let player = NativeEnginePlayer(muted: true)
        defer { player.close() }
        await player.open(input) { _ in
            player.setPresentationEnd(5)
            return 3.5
        }
        #expect(await NativeEngineFixtures.wait(10) { player.state == .ended }, "\(player.diagnostics)")
        #expect(player.currentTime == 5)
        #expect((player.duration ?? 0) > 9)
        player.setPresentationEnd(nil)
        player.seek(to: 7)
        player.play()
        #expect(await NativeEngineFixtures.wait(10) { player.state == .playing }, "\(player.diagnostics)")
        #expect(player.currentTime >= 7)
    }

    private final class Recorder {
        var ready = false
        var finished = false
        var error: Error?
    }

    private func session(start: Double = 0, rules: VPPlaybackSession.AuthoredRules) throws -> (VPPlaybackSession, Recorder,
                                                                                              VPPlaybackSession.Request) {
        let session = VPPlaybackSession(muted: true)
        let recorder = Recorder()
        session.onStateChanged = { [weak session] _ in if session?.isReadyToPlay == true { recorder.ready = true } }
        session.onFinish = { recorder.finished = true; recorder.error = $0 }
        let request = VPPlaybackSession.Request(stream: .nativeLocal(try NativeEngineFixtures.url("NativeMediaTwoEpisodes.mkv")),
                                                start: start, rules: rules)
        return (session, recorder, request)
    }

    private static let firstEpisode: ([VPPlaybackSession.Chapter], TimeInterval) -> Range<TimeInterval>? = { chapters, _ in
        chapters.count == 2 ? chapters[0].start..<chapters[1].start : nil
    }

    @Test func anEpisodeOfACombinedFileStopsAtItsBoundaryAndSaysSo() async throws {
        var rules = VPPlaybackSession.AuthoredRules()
        rules.section = Self.firstEpisode
        let (player, recorder, request) = try session(start: 3.5, rules: rules)
        defer { player.shutdown() }
        player.prepare(request)
        #expect(await NativeEngineFixtures.wait(10) { player.isReadyToPlay })
        #expect(player.authoredSection == 0..<5)
        #expect(player.activeAuthoredSection == 0..<5)
        player.play()
        #expect(await NativeEngineFixtures.wait(10) { recorder.finished })
        #expect(recorder.error == nil)
        #expect(player.completedSectionEnd == 5)
        #expect(player.currentTime == 5)

        // Seeking out plays the rest of the file; seeking back restores the episode limit.
        recorder.finished = false
        player.seek(to: 7)
        #expect(player.activeAuthoredSection == nil && player.completedSectionEnd == nil)
        // This one waits its turn behind the seek before it; the limit already reads as the viewer's place.
        player.seek(to: 4)
        #expect(player.activeAuthoredSection == 0..<5)
        #expect(await NativeEngineFixtures.wait(10) { recorder.finished }, "\(player.state) at \(player.currentTime)")
        #expect(recorder.error == nil)
        #expect(player.completedSectionEnd == 5 && player.currentTime == 5, "it stops at the episode's end again")
    }

    @Test func anAuthoredStartIsUsedWhenNothingWasSaved() async throws {
        var rules = VPPlaybackSession.AuthoredRules()
        rules.start = { chapters, _ in chapters.last?.start }
        let (player, _, request) = try session(rules: rules)
        defer { player.shutdown() }
        player.prepare(request)
        #expect(await NativeEngineFixtures.wait(10) { player.isReadyToPlay })
        #expect(player.initialPosition == 5)
        #expect(abs(player.currentTime - 5) < 0.2, "\(player.currentTime)")
    }

    @Test func aSavedPositionOutsideTheEpisodeIsRefusedWithTheTypedFailure() async throws {
        var rules = VPPlaybackSession.AuthoredRules()
        rules.validate = { requested, chapters, duration in
            .outsideEpisode(requested: requested, duration: duration, episodeStart: chapters.first?.start ?? 0)
        }
        let (player, recorder, request) = try session(start: 7, rules: rules)
        defer { player.shutdown() }
        player.prepare(request)
        #expect(await NativeEngineFixtures.wait(10) { recorder.finished })
        let failure = try #require(KSPlayerEngine.initialPositionMismatch(in: player))
        #expect(failure.requested == 7 && failure.authoredEpisodeStart == 0)
        #expect(recorder.error is VPPlaybackSession.StartRefusal)
        #expect(!player.isReadyToPlay)
    }
}

// MARK: - Subtitle preroll

@Suite("Native engine subtitle preroll", .serialized)
struct NativeEngineSubtitlePrerollTests {
    @Test func aLineThatBeganBeforeTheResumeKeyframeIsShownAtTheTarget() async throws {
        let (pipeline, opened) = try await NativeEngineFixtures.pipeline("NativeMediaLateCaption.mkv")
        defer { pipeline.stop() }
        pipeline.start(at: 9)
        _ = await NativeEngineFixtures.wait(10) { pipeline.video.level.count > 0 || pipeline.video.level.ended }
        let track = try #require(opened.subtitles.first)
        #expect(track.cues(at: 9).first?.text?.contains("began before the keyframe") == true, "cues: \(track.count)")
        #expect(pipeline.prerollCount == 1)
    }

    @Test func withNoSubtitleOnScreenASeekReadsNoPreroll() async throws {
        // The preroll reads ten seconds of the file before the real seek:
        // about 100 MB of an 80 Mbps title, for a line nobody would see.
        let (pipeline, _) = try await NativeEngineFixtures.pipeline("NativeMediaLateCaption.mkv")
        defer { pipeline.stop() }
        pipeline.setSubtitlesShown(false)
        pipeline.start(at: 9)
        _ = await NativeEngineFixtures.wait(10) { pipeline.video.level.count > 0 || pipeline.video.level.ended }
        #expect(pipeline.prerollCount == 0)
    }

    @Test func aSeekBackIntoWhatWasAlreadyReadNeedsNoPreroll() async throws {
        let (pipeline, opened) = try await NativeEngineFixtures.pipeline("NativeMediaLateCaption.mkv")
        defer { pipeline.stop() }
        pipeline.start(at: 0)
        let track = try #require(opened.subtitles.first)
        _ = await NativeEngineFixtures.wait(15) {
            _ = pipeline.video.pop(); _ = pipeline.audio.pop(); pipeline.consumed()
            return track.count >= 2
        }
        #expect(track.count >= 2)
        pipeline.seek(to: 9)
        _ = await NativeEngineFixtures.wait(10) { pipeline.video.level.count > 0 }
        #expect(pipeline.prerollCount == 0)
        #expect(!track.cues(at: 9).isEmpty)
    }
}

// MARK: - Default and the way back

// MARK: - Rotated recordings

@MainActor
@Suite("Native engine rotation", .serialized)
struct NativeEngineRotationTests {
    @Test func theDisplayMatrixGivesAClockwiseQuarterTurn() {
        let one: Int32 = 65_536, w: Int32 = 1 << 30
        #expect(NativeEngineVideoFormat.clockwiseRotation(matrix: [one, 0, 0, 0, one, 0, 0, 0, w]) == 0)
        // FFmpeg -display_rotation 90 (counterclockwise) → turn 270 clockwise.
        #expect(NativeEngineVideoFormat.clockwiseRotation(matrix: [0, -one, 0, one, 0, 0, 0, 0, w]) == 270)
        #expect(NativeEngineVideoFormat.clockwiseRotation(matrix: [0, one, 0, -one, 0, 0, 0, 0, w]) == 90)
        #expect(NativeEngineVideoFormat.clockwiseRotation(matrix: [-one, 0, 0, 0, -one, 0, 0, 0, w]) == 180)
        #expect(NativeEngineVideoFormat.clockwiseRotation(matrix: [0, 0, 0, 0, 0]) == 0)
    }

    @Test func aRotatedRecordingIsReadAndReportedUpright() async throws {
        let (pipeline, opened) = try await NativeEngineFixtures.pipeline("NativeMediaRotated.mp4")
        defer { pipeline.stop() }
        #expect(opened.width == 320 && opened.height == 180)
        #expect(opened.rotation == 270)

        let session = VPPlaybackSession(muted: true)
        defer { session.shutdown() }
        session.prepare(.init(stream: .nativeLocal(try NativeEngineFixtures.url("NativeMediaRotated.mp4"))))
        #expect(await NativeEngineFixtures.wait(10) { session.pictureRotation == 270 })
        #expect(session.naturalSize == CGSize(width: 180, height: 320))
        #expect(session.displaySize == CGSize(width: 180, height: 320))
        #expect(await NativeEngineFixtures.wait(5) { session.view.rotation == 270 })
    }

    @Test func theWindowLayerIsLaidOutTurned() throws {
        let view = NativeEngineVideoView(frame: CGRect(x: 0, y: 0, width: 300, height: 600))
        let layer = AVSampleBufferDisplayLayer()
        view.attach(layer)
        view.rotation = 270
        view.layoutIfNeeded()
        #expect(layer.bounds.size == CGSize(width: 600, height: 300))
        #expect(layer.position == CGPoint(x: 150, y: 300))
        let angle = atan2(layer.affineTransform().b, layer.affineTransform().a)
        #expect(abs(angle - (-.pi / 2)) < 0.001 || abs(angle - (3 * .pi / 2)) < 0.001, "\(angle)")
        #expect(layer.frame.size.width.rounded() == 300 && layer.frame.size.height.rounded() == 600)
    }

    @Test func roomFramesAreTurnedUpright() throws {
        // A 4×2 BGRA picture with a red top-left pixel.
        var source: CVPixelBuffer?
        let attributes = [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary] as CFDictionary
        #expect(CVPixelBufferCreate(kCFAllocatorDefault, 4, 2, kCVPixelFormatType_32BGRA, attributes, &source) == kCVReturnSuccess)
        let buffer = try #require(source)
        CVPixelBufferLockBaseAddress(buffer, [])
        let base = try #require(CVPixelBufferGetBaseAddress(buffer)).assumingMemoryBound(to: UInt8.self)
        let stride = CVPixelBufferGetBytesPerRow(buffer)
        for y in 0..<2 { for x in 0..<4 { let p = base + y * stride + x * 4; p[0] = 0; p[1] = 0; p[2] = 0; p[3] = 255 } }
        base[2] = 255  // red at (0, 0)
        CVPixelBufferUnlockBaseAddress(buffer, [])

        let rotator = NativePictureRotator()
        #expect(rotator.rotate(buffer, clockwise: 0) === buffer)
        let turned = try #require(rotator.rotate(buffer, clockwise: 90))
        #expect(CVPixelBufferGetWidth(turned) == 2 && CVPixelBufferGetHeight(turned) == 4)
        // A clockwise quarter turn moves the top-left pixel to the top-right.
        CVPixelBufferLockBaseAddress(turned, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(turned, .readOnly) }
        let out = try #require(CVPixelBufferGetBaseAddress(turned)).assumingMemoryBound(to: UInt8.self)
        let topRight = out + 1 * 4
        #expect(topRight[2] > 200 && out[2] < 50, "top-right red \(topRight[2]), top-left red \(out[2])")
        let upsideDown = try #require(rotator.rotate(buffer, clockwise: 180))
        #expect(CVPixelBufferGetWidth(upsideDown) == 4 && CVPixelBufferGetHeight(upsideDown) == 2)
    }
}

// MARK: - VPStudio Player streams on the LGPL FFmpeg

@MainActor
@Suite("VPStudio Player over HTTP on LGPL FFmpeg", .serialized)
struct KSPlayerLGPLStreamingTests {
    @Test func theLinkedFFmpegIsLGPLAndOpensHTTPStreams() async throws {
        let license = String(cString: avcodec_license())
        #expect(license.contains("LGPL") && !license.contains("GPL version 3"), "\(license)")
        #expect(!String(cString: avcodec_configuration()).contains("--enable-gpl"))
        let data = try Data(contentsOf: NativeEngineFixtures.url("NativeMediaTwoEpisodes.mkv"))
        let origin = try NativeMediaRangeFixtureServer(media: data, avAssetContentType: "video/x-matroska")
        defer { origin.stop() }
        let address = try origin.start()
        let stream = Fixtures.stream(url: address.absoluteString, codec: .h264, fileName: "NativeMediaTwoEpisodes.mkv")
            .markingTrustedConfiguredServerURL()
        let session = VPPlaybackSession(muted: true)
        defer { session.shutdown() }
        session.prepare(.init(stream: stream))
        #expect(await NativeEngineFixtures.wait(15) { session.isReadyToPlay || session.decoderState == .error },
                "\(session.state)")
        #expect(session.isReadyToPlay, "\(session.state)")
        #expect(session.duration > 9)
        #expect(!origin.receivedRequests.isEmpty)
    }
}
