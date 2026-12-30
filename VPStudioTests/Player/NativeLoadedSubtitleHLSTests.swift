import Foundation
import Testing
@testable import VPStudio

@Suite("Loaded subtitles on native HLS")
struct NativeLoadedSubtitleHLSTests {
    private func choice(_ track: Int32, language: String, name: String = "") -> NativeLoadedSubtitleHLS.Choice {
        .init(source: .init(id: Int(track) + 30, name: name, language: language, offset: 0, cues: []), track: track)
    }

    @Test func inheritingForcedSignsRequiresOneProvedCompatibleLanguage() throws {
        func forced(_ index: Int32, _ language: String) -> NativeMediaRemuxProducer.Track {
            .init(index: index, codec: .subRip, timeBase: .init(numerator: 1, denominator: 1_000),
                  language: language, title: nil, isDefault: false, isForced: true)
        }
        let exact = forced(3, "eng-US"), general = forced(2, "eng"), unrelated = forced(4, "en-GB")
        #expect(try NativeMediaVODPlan.forcedTrack(forLoadedLanguage: "en-US", in: [exact, general, unrelated]) == 3)
        #expect(try NativeMediaVODPlan.forcedTrack(forLoadedLanguage: "eng-US", in: [general, unrelated]) == 2)
        #expect(try NativeMediaVODPlan.forcedTrack(forLoadedLanguage: "en-US", in: [unrelated]) == nil)
        #expect(try NativeMediaVODPlan.forcedTrack(forLoadedLanguage: "und", in: [forced(1, "und")]) == nil)
        #expect(throws: NativeLoadedSubtitleComposition.Failure.invalidComposition) {
            try NativeMediaVODPlan.forcedTrack(forLoadedLanguage: "en", in: [exact, unrelated])
        }
        #expect(throws: NativeLoadedSubtitleComposition.Failure.invalidComposition) {
            try NativeMediaVODPlan.forcedTrack(forLoadedLanguage: "en", in: [general, forced(5, "en")])
        }
    }

    @Test func newTrackIsAddedToEveryVariantWithoutRenamingAudioOrReplacingThePicture() throws {
        let master = """
        #EXTM3U
        #EXT-X-VERSION:7
        #EXT-X-START:TIME-OFFSET=26.250000,PRECISE=YES
        #EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="AUDIO-aac",NAME="English (2)",URI="t1/index.m3u8"
        #EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="AUDIO-ac3",NAME="Français (3)",URI="t2/index.m3u8"
        #EXT-X-STREAM-INF:BANDWIDTH=100,CODECS="avc1.640028,mp4a.40.2",RESOLUTION=1280x720,AUDIO="AUDIO-aac"
        t0/index.m3u8
        #EXT-X-STREAM-INF:BANDWIDTH=200,CODECS="avc1.640028,ac-3",RESOLUTION=1280x720,AUDIO="AUDIO-ac3"
        t0/index.m3u8
        """
        let revised = String(decoding: try NativeLoadedSubtitleHLS.master(master, choices: [choice(3, language: "eng")]), as: UTF8.self)
        let expected = master
            .replacingOccurrences(of: "#EXT-X-STREAM-INF:BANDWIDTH=100", with:
                "#EXT-X-MEDIA:TYPE=SUBTITLES,GROUP-ID=\"SUBTITLES\",NAME=\"Loaded subtitle 4\",DEFAULT=NO,AUTOSELECT=NO,FORCED=NO,LANGUAGE=\"en\",URI=\"t3/index.m3u8\"\n#EXT-X-STREAM-INF:BANDWIDTH=100")
            .replacingOccurrences(of: "mp4a.40.2\"", with: "mp4a.40.2,wvtt\"")
            .replacingOccurrences(of: "ac-3\"", with: "ac-3,wvtt\"")
            .replacingOccurrences(of: ",AUDIO=\"AUDIO-aac\"\n", with: ",AUDIO=\"AUDIO-aac\",SUBTITLES=\"SUBTITLES\"\n")
            .replacingOccurrences(of: ",AUDIO=\"AUDIO-ac3\"\n", with: ",AUDIO=\"AUDIO-ac3\",SUBTITLES=\"SUBTITLES\"\n")
        #expect(revised == expected)
    }

    @Test func existingEmbeddedSubtitleRemainsAvailableAndAnInvalidLanguageCannotAlterTheManifest() throws {
        let master = """
        #EXTM3U
        #EXT-X-MEDIA:TYPE=SUBTITLES,GROUP-ID="SUBTITLES",NAME="English (2)",DEFAULT=YES,URI="t1/index.m3u8"
        #EXT-X-STREAM-INF:BANDWIDTH=100,CODECS="avc1.640028,wvtt",RESOLUTION=1280x720,SUBTITLES="SUBTITLES"
        t0/index.m3u8
        """
        let revised = String(decoding: try NativeLoadedSubtitleHLS.master(master, choices: [choice(2, language: "\"\n#EXT-X-ENDLIST")]), as: UTF8.self)
        #expect(revised.replacingOccurrences(of: "#EXT-X-MEDIA:TYPE=SUBTITLES,GROUP-ID=\"SUBTITLES\",NAME=\"Loaded subtitle 3\",DEFAULT=NO,AUTOSELECT=NO,FORCED=NO,URI=\"t2/index.m3u8\"\n",
            with: "") == master)
    }

    @Test func sameLanguageAndDuplicateTitleKeepDistinctNativeIdentitiesWithoutAttributeInjection() throws {
        let master = """
        #EXTM3U
        #EXT-X-STREAM-INF:BANDWIDTH=100,CODECS="avc1.640028"
        t0/index.m3u8
        """
        let title = "Notes\",DEFAULT=YES\n#EXT-X-ENDLIST\u{202E}"
        let first = choice(3, language: "eng", name: title)
        let second = choice(4, language: "en", name: title)
        let result = String(decoding: try NativeLoadedSubtitleHLS.master(master, choices: [first, second]), as: UTF8.self)
        #expect(first.name != second.name && first.id != second.id)
        #expect(!result.contains("\n#EXT-X-ENDLIST") && !result.contains("DEFAULT=YES\"") && !result.contains("\u{202E}"))
        #expect(result.contains("URI=\"t3/index.m3u8\"") && result.contains("URI=\"t4/index.m3u8\""))
        #expect(result.components(separatedBy: ",LANGUAGE=\"en\"").count == 3)
        #expect(result.components(separatedBy: ",wvtt\"").count == 2)
    }

    @Test func loadedRefreshKeepsTheSourceOnsetClearAndFullSampleAtSegmentSeams() throws {
        let cue = NativeSubtitleCue(trackIndex: 3, start: 1_750, duration: 1_370,
            timeBase: .init(numerator: 1, denominator: 1_000), text: "Rejoin the active line")
        let left = try #require(NativeLoadedSubtitleHLS.refreshedCues([cue][...], in: 0..<2_500, byteBudget: 8_192))
        let right = try #require(NativeLoadedSubtitleHLS.refreshedCues([cue][...], in: 2_500..<4_000, byteBudget: 8_192))
        #expect(left.map(\.start) == [1_750, 2_250] && left.map(\.duration) == [500, 500])
        #expect(right.map(\.start) == [2_250, 2_750] && right.map(\.duration) == [500, 370])
        #expect((left + right).allSatisfy { $0.trackIndex == cue.trackIndex && $0.text == cue.text })
        let earlier = String(decoding: try NativeSubtitleWebVTT.data(cues: left,
            intervalStartMilliseconds: 0, intervalEndMilliseconds: 2_500), as: UTF8.self)
        let later = String(decoding: try NativeSubtitleWebVTT.data(cues: right,
            intervalStartMilliseconds: 2_500, intervalEndMilliseconds: 4_000), as: UTF8.self)
        let crossing = try #require(earlier.split(separator: "\n").first { $0.hasPrefix("vp-3-2250-2750-") })
        #expect(later.split(separator: "\n").contains(crossing))
        #expect(later.contains("00:00:02.750 --> 00:00:03.120"))
        #expect(NativeLoadedSubtitleHLS.refreshedCues([cue][...], in: 3_120..<4_000, byteBudget: 8_192)?.isEmpty == true)
    }

    @Test func refreshBudgetRejectsExpansionWhileOriginalCueStillFits() throws {
        let cue = NativeSubtitleCue(trackIndex: 3, start: 0, duration: 12_000,
            timeBase: .init(numerator: 1, denominator: 1_000), text: String(repeating: "A", count: 32_768))
        let limit = NativeMediaLoopbackResource.subtitle(track: 3, sequence: 0).maximumBytes - 128
        #expect(NativeLoadedSubtitleHLS.refreshedCues([cue][...], in: 0..<12_000, byteBudget: limit) == nil)
        let original = try NativeSubtitleWebVTT.data(cues: [cue], intervalStartMilliseconds: 0, intervalEndMilliseconds: 12_000)
        #expect(original.count < limit)
    }

    @Test func subtitlePlaylistUsesTheExactOriginalDurationsAndRejectsNonIndexedSegments() throws {
        let source = """
        #EXTM3U
        #EXT-X-START:TIME-OFFSET=2.125000,PRECISE=YES
        #EXT-X-VERSION:7
        #EXT-X-PLAYLIST-TYPE:VOD
        #EXT-X-TARGETDURATION:5
        #EXT-X-MEDIA-SEQUENCE:0
        #EXT-X-INDEPENDENT-SEGMENTS
        #EXT-X-MAP:URI="init.mp4"
        #EXTINF:4.004167,
        s0.m4s
        #EXTINF:1.264750,
        s1.m4s
        #EXT-X-ENDLIST
        """
        let result = String(decoding: try NativeLoadedSubtitleHLS.captionPlaylist(source, count: 2), as: UTF8.self)
        #expect(result == source.replacingOccurrences(of: "#EXT-X-INDEPENDENT-SEGMENTS\n#EXT-X-MAP:URI=\"init.mp4\"\n", with: "")
            .replacingOccurrences(of: ".m4s", with: ".vtt"))
        #expect(throws: NativeMediaVODPlan.Failure.unsupported) {
            try NativeLoadedSubtitleHLS.captionPlaylist(source.replacingOccurrences(of: "s1.m4s", with: "s2.m4s"), count: 2)
        }
    }
}
