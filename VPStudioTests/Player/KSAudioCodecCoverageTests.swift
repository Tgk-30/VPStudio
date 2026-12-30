import Libavcodec
import Testing

/// KSPlayer is the default engine. Each audio format found in releases must
/// have a decoder compiled into its FFmpeg, so a dependency update can't drop
/// one without a failing test. Decoding only; no audio is played.
@Suite("VPStudio Player audio codec coverage")
struct KSAudioCodecCoverageTests {
    static let required: [(String, AVCodecID)] = [
        ("AAC", AV_CODEC_ID_AAC), ("AAC LATM", AV_CODEC_ID_AAC_LATM),
        ("Dolby Digital", AV_CODEC_ID_AC3), ("Dolby Digital Plus / Atmos", AV_CODEC_ID_EAC3),
        ("Dolby TrueHD / Atmos", AV_CODEC_ID_TRUEHD), ("DTS / DTS-HD", AV_CODEC_ID_DTS),
        ("Opus", AV_CODEC_ID_OPUS), ("Vorbis", AV_CODEC_ID_VORBIS), ("FLAC", AV_CODEC_ID_FLAC),
        ("ALAC", AV_CODEC_ID_ALAC), ("MP3", AV_CODEC_ID_MP3), ("MP2", AV_CODEC_ID_MP2),
        ("PCM 16-bit", AV_CODEC_ID_PCM_S16LE), ("PCM 24-bit", AV_CODEC_ID_PCM_S24LE),
        ("Blu-ray PCM", AV_CODEC_ID_PCM_BLURAY), ("DVD PCM", AV_CODEC_ID_PCM_DVD),
        ("WMA", AV_CODEC_ID_WMAV2),
    ]

    @Test(arguments: required.map(\.0))
    func ffmpegCanDecode(_ name: String) throws {
        let id = try #require(Self.required.first { $0.0 == name }?.1)
        #expect(avcodec_find_decoder(id) != nil, "No decoder for \(name)")
    }
}
