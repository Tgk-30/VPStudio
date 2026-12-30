import Foundation
import Testing
@testable import VPStudio

private final class CaptionClockMarker: NSObject {}

@Suite("Indexed subtitles delivered to Expanded")
struct NativeExpandedCaptionClockTests {
    typealias Producer = NativeMediaRemuxProducer

    // Only metadata and subtitle blocks are needed; no player, endpoint, or decoder.
    private func fixture(legacy: Bool = false, forced: Bool = false, shift: Int64 = 0) throws
        -> (NativeMediaVODPlan, NativeMediaFileReader) {
        let name = legacy ? "NativeIndexedLegacyWebVTTSilent" : "NativeIndexedMatroskaWebVTTSilent"
        let directory = TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent()
        let url = Bundle(for: CaptionClockMarker.self).url(forResource: name, withExtension: "mkv")
            ?? directory.appendingPathComponent("Fixtures/NativeMedia/\(name).mkv")
        let reader = try NativeMediaFileReader(url: url)
        let catalog = try NativeMatroskaCueCatalog.read(from: reader)
        let config = try #require(catalog.tracks.first?.codecPrivate)
        func integer(_ value: UInt32) -> Data { Data((0..<4).map { UInt8((value >> ((3 - $0) * 8)) & 255) }) }
        func box(_ type: String, _ payload: Data) -> Data { integer(UInt32(payload.count + 8)) + Data(type.utf8) + payload }
        var visual = Data(repeating: 0, count: 78)
        visual[24] = 5; visual[26] = 2; visual[27] = 208
        var moov = box("stsd", integer(0) + integer(1) + box("avc1", visual + box("avcC", config)))
        for type in ["stbl", "minf", "mdia", "trak", "moov"] { moov = box(type, moov) }
        func track(_ i: Int32, _ codec: Producer.Codec, _ language: String?) -> Producer.Track {
            .init(index: i, codec: codec, timeBase: .init(numerator: 1, denominator: 1_000), language: language,
                  title: nil, isDefault: i == 0, isForced: forced && i == 2)
        }
        let tracks = [track(0, .h264, nil), track(1, .webVTT, "eng"), track(2, .subRip, forced ? "eng" : "fra")]
        let manifest = Producer.Manifest(sessionID: UUID(), tracks: tracks, sourceDuration: 6, requestedSourceTime: 0,
            decodeAnchorSourceTime: 0, timestampShiftMicroseconds: shift, trackOffsets: [0: shift / 1_000], trackDecodeStarts: [0: 0])
        let plan = try NativeMediaVODPlan(catalog: catalog, manifest: manifest,
            initializations: [0: box("ftyp", Data("isom".utf8)) + moov], frameDuration: 0.04)
        return (plan, reader)
    }

    @Test(arguments: [false, true])
    func authoredClockFollowsWindowAcrossColdSeams(legacy: Bool) async throws {
        try await Task.detached {
            let (plan, reader) = try fixture(legacy: legacy, shift: 83_000)
            let master = plan.playlists[.master]
            var expectedPlan = plan
            try expectedPlan.preferStartup(at: 2.6)
            for offset in [-10_000, -2_000, -300, 100, 1_000, 1_500, 2_400, 10_000] {
                let timing = try #require(NativeIndexedSubtitleTiming(track: 1, milliseconds: offset))
                let hls = try NativeLoadedSubtitleHLS(plan: plan, sources: [], requiredID: nil,
                                                      sourceTime: 2.6, indexedTiming: timing)
                #expect(hls.choices.isEmpty)
                #expect(!hls.usesIndexedTiming(.segment(track: 0, sequence: 0)))
                #expect(try hls.response(.playlist(track: 1)) == expectedPlan.playlists[.playlist(track: 1)])
                for i in [1, 2, 0] {
                    let resource = NativeMediaLoopbackResource.subtitle(track: 1, sequence: i)
                    let response = try hls.indexedResponse(resource, plan: plan, from: reader)
                    let vtt = String(decoding: response, as: UTF8.self)
                    let cues = SubtitleParser.parseVTT(vtt)
                    #expect(vtt.contains("LOCAL:00:00:0\(i * 2).083,MPEGTS:\((i * 2_000 + 83) * 90)"))
                    for t in stride(from: i * 2_000, to: (i + 1) * 2_000, by: 25) {
                        let lookup = t + offset
                        let clock = Double(t + 83) / 1_000
                        let active = cues.filter { $0.startTime <= clock && clock < $0.endTime }
                        let expected = (250..<1_100).contains(lookup) ? "First signal" :
                            (1_500..<2_700).contains(lookup) ? "Light ahead" :
                            (4_200..<5_300).contains(lookup) ? "Last signal" : ""
                        #expect(active.map(\.text).joined() == expected)
                    }
                    if offset == -300, i < 2 {
                        #expect(vtt.contains("sign-42\n00:00:01.883 --> 00:00:03.083 line:10%,start"))
                        #expect(vtt.contains("Light <00:00:02.583><b>ahead</b>"))
                    }
                    if offset == 2_400, i == 0 {
                        #expect(vtt.contains("Light <b>ahead</b>"))
                        #expect(vtt.contains("00:00:00.083 --> 00:00:00.383"))
                    }
                }
            }
            #expect(plan.playlists[.master] == master)
            let baseline = try plan.subtitleInterval(track: 1, interval: 2..<4, from: reader)
            #expect(baseline.cues.first?.start == 1_583)
        }.value
    }

    @Test func anImportAndForcedPartnerKeepSeparateClocks() async throws {
        try await Task.detached {
            let (plan, reader) = try fixture(forced: true)
            let source = NativeLoadedSubtitleHLS.Source(id: 99, name: "Notes", language: "eng", offset: 0.25,
                cues: [.init(id: 0, startTime: 1, endTime: 2, text: "Independent")])
            let clock = try #require(NativeIndexedSubtitleTiming(track: 1, milliseconds: 1_000))
            let hls = try NativeLoadedSubtitleHLS(plan: plan, sources: [source], requiredID: nil,
                sourceTime: 0, indexedTiming: clock)
            let track = try #require(hls.choices.first?.track)
            let imported = NativeMediaLoopbackResource.subtitle(track: track, sequence: 0)
            #expect(!hls.usesIndexedTiming(imported))
            #expect(hls.forcedTrack(for: imported) == 2)
            let forced = try plan.subtitleInterval(track: 2, interval: 0..<2, from: reader)
            let regular = try NativeLoadedSubtitleHLS(plan: plan, sources: [source], requiredID: 99, sourceTime: 0)
            #expect(try regular.response(imported, forced: forced) == hls.response(imported, forced: forced))
            let mixed = try hls.indexedResponse(.subtitle(track: 1, sequence: 0), plan: plan, from: reader)
            let signs = try hls.indexedResponse(.subtitle(track: 2, sequence: 0), plan: plan, from: reader)
            #expect(String(decoding: mixed, as: UTF8.self).contains("Repere francais"))
            #expect(String(decoding: signs, as: UTF8.self).contains("Repere francais"))
            #expect(!String(decoding: signs, as: UTF8.self).contains("ahead"))
        }.value
    }

    @Test func noSyntheticChoiceOrOffsetOnAnUnownedTrack() async throws {
        #expect(NativeIndexedSubtitleTiming(track: 1, milliseconds: 0) == nil)
        #expect(NativeIndexedSubtitleTiming(track: nil, milliseconds: 500) == nil)
        #expect(NativeIndexedSubtitleTiming(track: 1, milliseconds: .max) == nil)
        try await Task.detached {
            let (plan, _) = try fixture()
            for id in [0, 7] {
                let clock = try #require(NativeIndexedSubtitleTiming(track: Int32(id), milliseconds: 100))
                #expect(throws: NativeMediaVODPlan.Failure.unsupportedInventory) {
                    try NativeLoadedSubtitleHLS(plan: plan, sources: [], requiredID: nil, sourceTime: 0, indexedTiming: clock)
                }
            }
        }.value
    }
}
