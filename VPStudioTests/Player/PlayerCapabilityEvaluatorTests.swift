import Testing
import Foundation
@testable import VPStudio

@Suite("PlayerCapabilityEvaluator")
struct PlayerCapabilityEvaluatorTests {

    private func stream(
        quality: VideoQuality = .hd1080p,
        hdr: HDRFormat = .sdr,
        audio: AudioFormat = .aac
    ) -> StreamInfo {
        StreamInfo(
            streamURL: URL(string: "https://example.com/video.mp4")!,
            quality: quality,
            codec: .h264,
            audio: audio,
            source: .unknown,
            hdr: hdr,
            fileName: "video.mp4",
            sizeBytes: nil,
            debridService: "test"
        )
    }

    @Test func formatLabelsKeepFileTagsSeparateFromPlaybackClaims() {
        #expect(PlayerSourceFormat.label(quality: .unknown, hdr: .sdr, audio: .unknown, codec: .unknown) == nil)
        #expect(PlayerSourceFormat.label(quality: .unknown, hdr: .dolbyVision, audio: .trueHD, codec: .unknown)
                == "Dolby Vision · Dolby TrueHD")
        #expect(PlayerSourceFormat.label(quality: .unknown, hdr: .hdr10Plus, audio: .dtsHDMA, codec: .unknown)
                == "HDR10+ · DTS-HD")
        #expect(HDRPreference.dolbyVision.fileTagPreference == "Dolby Vision")
        #expect(HDRPreference.hdr10.fileTagPreference == "HDR10 / HDR10+")
        #expect(HDRPreference(rawValue: "dolby_vision") == .dolbyVision)
        #expect(HDRPreference(rawValue: "hdr10") == .hdr10)
        for (audio, name) in [(AudioFormat.atmos, "Dolby Atmos"), (.trueHD, "Dolby TrueHD"), (.dtsHDMA, "DTS-HD")] {
            #expect(PlayerCapabilityEvaluator.warnings(for: stream(audio: audio))
                    == ["\(name) source. Spatial audio depends on your player and listening device."])
        }
        for (audio, name) in [(AudioFormat.dts, "DTS"), (.ac3, "Dolby Digital (AC-3)"), (.eac3, "Dolby Digital Plus (E-AC-3)")] {
            #expect(PlayerSourceFormat.label(quality: .unknown, hdr: .sdr, audio: audio, codec: .unknown) == name)
        }
        let tip = PlayerLoadingTipCatalog.allTips.first { $0.id == "dolby-vision" }
        #expect(tip?.text == "Check the file details for HDR formats such as Dolby Vision and HDR10+.")
    }

    @Test func noWarningsForPlainStream() {
        let warnings = PlayerCapabilityEvaluator.warnings(for: stream())
        #expect(warnings.isEmpty)
    }

    @Test func warnsFor4KStream() {
        let warnings = PlayerCapabilityEvaluator.warnings(for: stream(quality: .uhd4k))
        #expect(warnings.count == 1)
        #expect(warnings.first?.contains("4K") == true)
    }

    @Test func warnsForHDRStream() {
        let warnings = PlayerCapabilityEvaluator.warnings(for: stream(hdr: .hdr10))
        #expect(warnings.count == 1)
        #expect(warnings.first?.contains("HDR") == true)
    }

    @Test func warnsForDolbyVision() {
        let warnings = PlayerCapabilityEvaluator.warnings(for: stream(hdr: .dolbyVision))
        #expect(warnings.count == 1)
        #expect(warnings == ["Dolby Vision source. The picture depends on your display and player."])
    }

    @Test func warnsForSpatialAudio() {
        let warnings = PlayerCapabilityEvaluator.warnings(for: stream(audio: .atmos))
        #expect(warnings.count == 1)
        #expect(warnings.first?.contains("Spatial") == true)
    }

    @Test func warnsForDtsHDMA() {
        let warnings = PlayerCapabilityEvaluator.warnings(for: stream(audio: .dtsHDMA))
        #expect(warnings.count == 1)
        #expect(warnings.first?.contains("Spatial") == true)
    }

    @Test func warnsForTrueHD() {
        let warnings = PlayerCapabilityEvaluator.warnings(for: stream(audio: .trueHD))
        #expect(warnings.count == 1)
        #expect(warnings.first?.contains("Spatial") == true)
    }

    @Test func noWarningForNonSpatialAudio() {
        let warnings = PlayerCapabilityEvaluator.warnings(for: stream(audio: .aac))
        #expect(warnings.isEmpty)
    }

    @Test func cumulativeWarningsFor4KHDRAtmos() {
        let warnings = PlayerCapabilityEvaluator.warnings(for: stream(
            quality: .uhd4k,
            hdr: .dolbyVision,
            audio: .atmos
        ))
        #expect(warnings.count == 3)
    }
}
