import CoreMedia
import Foundation
import Testing
@testable import VPStudio

@Suite("Native HLS published media descriptions", .serialized)
struct NativeMediaHLSVideoDescriptionTests {
    @Test func maximumCadenceRequiresAuthoredMatchingFrameDuration() {
        #expect(NativeMediaVODPlan.verifiedMaximumFrameRate(defaultDurationNanoseconds: 41_666_666, frameDuration: 1 / 24.0).map { abs($0 - 24) < 0.00001 } == true)
        #expect(NativeMediaVODPlan.verifiedMaximumFrameRate(defaultDurationNanoseconds: 41_708_333, frameDuration: 1_001 / 24_000.0).map { abs($0 - 24_000 / 1_001.0) < 0.00001 } == true)
        #expect(NativeMediaVODPlan.verifiedMaximumFrameRate(defaultDurationNanoseconds: 8_333_333, frameDuration: 1 / 120.0) == 120)
        for duration: Int64? in [nil, 0, -1, Int64.max, 1] {
            #expect(NativeMediaVODPlan.verifiedMaximumFrameRate(defaultDurationNanoseconds: duration, frameDuration: 1 / 24.0) == nil)
        }
        for actual in [Double.nan, .infinity, 0, 1 / 25.0] {
            #expect(NativeMediaVODPlan.verifiedMaximumFrameRate(defaultDurationNanoseconds: 41_666_666, frameDuration: actual) == nil)
        }
    }

    @Test func avcKeepsProfileCompatibilityAndLeadingLevelDigits() throws {
        let value = try NativeMediaHLSVideoDescription(initialization: Self.movie(configuration: Data([1, 100, 0, 10, 255, 225, 0])))
        #expect(value.codec == "avc1.64000a" && value.resolution == "1280x720")
    }

    @Test func hevcReversesCompatibilityBitsAndRetainsAllMeaningfulConstraintBytes() throws {
        var configuration = Data(repeating: 0, count: 23)
        configuration[0] = 1; configuration[1] = 1; configuration[2] = 0x60
        configuration[6] = 0x90; configuration[12] = 93
        #expect(try NativeMediaHLSVideoDescription(initialization: Self.movie(type: "hvc1", configuration: configuration)).codec == "hvc1.1.6.L93.90")
        configuration[1] = 0xa2; configuration[2] = 0xa0
        configuration[6] = 0; configuration[7] = 0x80; configuration[8] = 1; configuration[12] = 153
        #expect(try NativeMediaHLSVideoDescription(initialization: Self.movie(type: "hvc1", configuration: configuration)).codec == "hvc1.B2.5.H153.00.80.01")
        configuration.replaceSubrange(6..<12, with: Data(repeating: 0, count: 6))
        #expect(try NativeMediaHLSVideoDescription(initialization: Self.movie(type: "hvc1", configuration: configuration)).codec.hasSuffix(".00"))
    }

    @Test func presentationResolutionRetainsCleanApertureAndPixelAspect() throws {
        let aperture = [1_260, 1, 700, 1, 0, 1, 0, 1].reduce(into: Data()) { $0 += Self.integer(UInt32($1)) }
        let children = Self.box("clap", aperture) + Self.box("pasp", Self.integer(4) + Self.integer(3))
        #expect(try NativeMediaHLSVideoDescription(initialization: Self.movie(extra: children)).resolution == "1680x700")
        #expect(throws: (any Error).self) { try NativeMediaHLSVideoDescription(initialization: Self.movie(extra: Self.box("pasp", Self.integer(1) + Self.integer(0)))) }
        #expect(throws: (any Error).self) { try NativeMediaHLSVideoDescription(initialization: Self.movie(extra: Self.box("clap", Data(repeating: 0, count: 32)))) }
    }

    @Test func exactGeometryDoesNotConfuseEncodedSizeAndRoundedDisplaySize() throws {
        func format(aspectNumerator: UInt32, aspectDenominator: UInt32, shift: Int32 = -5,
                    shiftDenominator: UInt32 = 2) throws -> NativeMediaHLSVideoDescription {
            let aperture: [UInt32] = [1_260, 1, 700, 1, UInt32(bitPattern: shift), shiftDenominator, 0, 1]
            let children = Self.box("clap", aperture.reduce(into: Data()) { $0 += Self.integer($1) })
                + Self.box("pasp", Self.integer(aspectNumerator) + Self.integer(aspectDenominator))
            return try NativeMediaHLSVideoDescription(initialization: Self.movie(extra: children))
        }

        let source = try format(aspectNumerator: 4, aspectDenominator: 3)
        let same = try format(aspectNumerator: 8, aspectDenominator: 6, shift: -10, shiftDenominator: 4)
        let shifted = try format(aspectNumerator: 4, aspectDenominator: 3, shift: 0)
        let roundedLookalike = try format(aspectNumerator: 40_001, aspectDenominator: 30_000)
        #expect(source.resolution == "1680x700" && roundedLookalike.resolution == source.resolution)
        #expect(same.preservesPictureGeometry(of: source, codedWidth: 1_280, codedHeight: 720))
        #expect(!same.preservesPictureGeometry(of: source, codedWidth: 1_680, codedHeight: 700))
        #expect(!shifted.preservesPictureGeometry(of: source, codedWidth: 1_280, codedHeight: 720))
        #expect(!roundedLookalike.preservesPictureGeometry(of: source, codedWidth: 1_280, codedHeight: 720))
        #expect(throws: (any Error).self) { try format(aspectNumerator: 4, aspectDenominator: 3, shiftDenominator: 0) }
    }

    @Test func hdrRangeComesFromActualMainTenColourNotAReleaseLabel() throws {
        var configuration = Data(repeating: 0, count: 23)
        configuration[0] = 1; configuration[1] = 2; configuration[17] = 2; configuration[18] = 2
        for (transfer, range) in [(16, "PQ"), (18, "HLG")] {
            let colour = Data("nclx".utf8) + Data([0, 9, 0, UInt8(transfer), 0, 9, 0])
            let value = try NativeMediaHLSVideoDescription(initialization: Self.movie(type: "hvc1", configuration: configuration, extra: Self.box("colr", colour)))
            #expect(value.videoRange == range)
        }
        let hdr = Self.box("colr", Data("nclx".utf8) + Data([0, 9, 0, 16, 0, 9, 0]))
        var eightBit = configuration; eightBit[17] = 0; eightBit[18] = 0
        var wrongProfile = configuration; wrongProfile[1] = 1
        for config in [eightBit, wrongProfile] {
            #expect(throws: (any Error).self) { try NativeMediaHLSVideoDescription(initialization: Self.movie(type: "hvc1", configuration: config, extra: hdr)) }
        }
        #expect(try NativeMediaHLSVideoDescription(initialization: Self.movie()).videoRange == nil)
        #expect(throws: (any Error).self) { try NativeMediaHLSVideoDescription(initialization: Self.movie(extra: Self.box("colr", Data([0, 0])))) }
    }

    @Test func localHEVCHDRSignatureRequiresColourAndKeepsMetadataAndRangeSeparate() throws {
        typealias Signature = NativeMediaHLSVideoDescription.HEVCSignal
        let hlg = kCMFormatDescriptionTransferFunction_ITU_R_2100_HLG as String
        func format(transfer: String = kCMFormatDescriptionTransferFunction_SMPTE_ST_2084_PQ as String,
                    light: Data? = nil, fullRange: Bool = false,
                    mainTen: Bool = true, dolby: Bool = false,
                    matrix: String = kCMFormatDescriptionYCbCrMatrix_ITU_R_2020 as String) throws -> CMVideoFormatDescription {
            // Header-only description for qualification; real coded packets
            // are exercised by the local rendition fixture journey.
            var configuration = Data(repeating: 0, count: 23)
            configuration[0] = 1; configuration[1] = 2; configuration[16] = 1
            configuration[17] = mainTen ? 2 : 0; configuration[18] = mainTen ? 2 : 0
            var atoms = ["hvcC": configuration]
            if dolby { atoms["dvvC"] = Data([1, 0, 0, 0]) }
            var values: [String: Any] = [
                kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms as String: atoms,
                kCMFormatDescriptionExtension_TransferFunction as String: transfer,
                kCMFormatDescriptionExtension_ColorPrimaries as String: kCMFormatDescriptionColorPrimaries_ITU_R_2020,
                kCMFormatDescriptionExtension_YCbCrMatrix as String: matrix,
                kCMFormatDescriptionExtension_FullRangeVideo as String: fullRange,
            ]
            values[kCMFormatDescriptionExtension_ContentLightLevelInfo as String] = light
            var description: CMVideoFormatDescription?
            let status = CMVideoFormatDescriptionCreate(allocator: nil, codecType: kCMVideoCodecType_HEVC,
                width: 320, height: 180, extensions: values as CFDictionary, formatDescriptionOut: &description)
            try #require(status == noErr)
            return try #require(description)
        }
        let source = try #require(Signature(format: format(light: Data([0x03, 0xe8, 0x01, 0x90]))))
        #expect(source.videoRange == "PQ")
        #expect(try Signature(format: format(light: Data([0x03, 0xe8, 0x01, 0x90]))) == source)
        #expect(try Signature(format: format(light: Data([0x03, 0xe8, 0x01, 0x91]))) != source)
        #expect(try Signature(format: format(light: Data([0x03, 0xe8, 0x01, 0x90]), fullRange: true)) != source)
        #expect(try Signature(format: format(transfer: hlg))?.videoRange == "HLG")
        #expect(try Signature(format: format(mainTen: false)) == nil)
        #expect(try Signature(format: format(dolby: true)) == nil)
        #expect(try Signature(format: format(matrix: kCMFormatDescriptionYCbCrMatrix_ITU_R_709_2 as String)) == nil)
        #expect(try Signature(format: format(light: Data([0x03, 0xe8, 0x01]))) == nil)
    }

    @Test func rejectsTruncationAmbiguityUnboundedBoxesAndMisplacedCodecSignatures() {
        let valid = Self.movie()
        for count in 0..<valid.count {
            #expect(throws: (any Error).self) { try NativeMediaHLSVideoDescription(initialization: valid.prefix(count)) }
        }
        for value in [Self.movie(type: "hev1"), Self.movie(configuration: Data([0, 100, 0, 10, 255, 225, 0])),
                      Self.movie(extra: Self.box("avcC", Data(repeating: 0, count: 7))),
                      Self.movie(extra: Self.box("pasp", Data(repeating: 0, count: 7))),
                      Self.movie(entries: 2), Self.box("free", valid),
                      Self.integer(UInt32.max) + Data("moov".utf8), Data(repeating: 0, count: 4 * 1_024 * 1_024 + 1)] {
            #expect(throws: (any Error).self) { try NativeMediaHLSVideoDescription(initialization: value) }
        }
        let prefixed = Data([4, 3, 2, 1]) + valid
        let sliced = try? NativeMediaHLSVideoDescription(initialization: prefixed.dropFirst(4))
        #expect(sliced?.resolution == "1280x720")
        let movie = valid.dropFirst(12)
        let extended = Self.integer(1) + Data("moov".utf8) + Self.integer(0) + Self.integer(UInt32(movie.count + 8)) + movie.dropFirst(8)
        let largeHeader = try? NativeMediaHLSVideoDescription(initialization: extended)
        #expect(largeHeader?.resolution == "1280x720")
    }

    @Test func videoOnlyMasterDoesNotInventAudioOrSubtitleFormats() throws {
        let plan = try Self.videoOnlyPlan()
        let master = String(decoding: try #require(plan.playlists[.master]), as: UTF8.self)
        #expect(master.contains("CODECS=\"avc1.64000a\",RESOLUTION=1280x720"))
        #expect(!master.contains("AUDIO=") && !master.contains("SUBTITLES=") && !master.contains("wvtt") && !master.contains("mp4a"))
    }

    @Test func importedTTMLWritesEmphasisAndExactTimingIntoTheNativeWebVTT() async throws {
        let xml = """
            <tt xmlns="http://www.w3.org/ns/ttml" xmlns:s="http://www.w3.org/ns/ttml#styling">
              <body><div><p begin="250ms" end="1750ms">Watch <span s:fontStyle="italic"
                s:textDecoration="underline">now</span> &amp; &lt;Exit&gt;.</p></div></body>
            </tt>
            """
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).en.ttml")
        try Data(xml.utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let prepared = try await ExternalSubtitleFileImportTransaction.prepareFile(url)
        let source = NativeLoadedSubtitleHLS.Source(id: 61, name: "Imported TTML", language: "en", offset: 0.125,
            cues: prepared.timeline.cues, styles: prepared.timeline.styles)
        // Authored caption resources only. No media source, server, or player.
        let rendition = try NativeLoadedSubtitleHLS(plan: Self.videoOnlyPlan(), sources: [source], requiredID: 61, sourceTime: 0)
        let track = try #require(rendition.choices.first?.track)
        let response = try rendition.response(.subtitle(track: track, sequence: 0))
        let vtt = String(decoding: try #require(response), as: UTF8.self)
        let lines = vtt.split(separator: "\n").map(String.init)
        #expect(lines.filter { $0.contains(" --> ") } == [
            "00:00:00.125 --> 00:00:00.625", "00:00:00.625 --> 00:00:01.125", "00:00:01.125 --> 00:00:01.625"
        ])
        #expect(lines.filter { $0.hasPrefix("Watch ") } == Array(repeating: "Watch <i><u>now</u></i> &amp; &lt;Exit&gt;.", count: 3))
    }

    @Test func logicalWebVTTAlignmentSurvivesAuthoredHLSAndTheNativeWindowCache() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).ar.vtt")
        try Data("""
            WEBVTT

            00:00.250 --> 00:01.750 line:12%,start position:15%,line-left size:40% align:start
            <b>المحطة</b>
            """.utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let prepared = try await ExternalSubtitleFileImportTransaction.prepareFile(url)
        let source = NativeLoadedSubtitleHLS.Source(id: 62, name: "Imported WebVTT", language: "ar", offset: 0.125,
            cues: prepared.timeline.cues, styles: prepared.timeline.styles)
        let rendition = try NativeLoadedSubtitleHLS(plan: Self.videoOnlyPlan(), sources: [source], requiredID: 62, sourceTime: 0)
        let track = try #require(rendition.choices.first?.track)
        let response = try #require(try rendition.response(.subtitle(track: track, sequence: 0)))
        let document = String(decoding: response, as: UTF8.self)
        let first = try #require(document.split(separator: "\n").first { $0.contains(" --> ") })
        #expect(first == "00:00:00.125 --> 00:00:00.625 line:12.00000%,start position:15.00000%,line-left size:40.00000% align:start")
        #expect(document.contains("<b>المحطة</b>"))
        let entry = try #require(NativeAuthoredCaptionCache.Entry(webVTT: response, track: track, sequence: 0,
            sourceInterval: 0..<2, clockOffset: 0, preservesStyling: true))
        let placement = try #require(entry.styles[1]?.placement)
        #expect(placement.x == 0.15 && placement.horizontal == .first && placement.textAlignment == .last)
    }

    private static func videoOnlyPlan() throws -> NativeMediaVODPlan {
        let configuration = Data([1, 100, 0, 10, 255, 225, 0])
        let catalog = NativeMatroskaCueCatalog(sourceLength: 128, timestampScaleNanoseconds: 1_000_000, durationTicks: 2_000,
            tracks: [.init(number: 1, type: 1, codecID: "V_MPEG4/ISO/AVC", codecPrivate: configuration)],
            cues: [.init(trackNumber: 1, start: 0, duration: nil, clusterOffset: 64, relativeOffset: nil)])
        let track = NativeMediaRemuxProducer.Track(index: 0, codec: .h264, timeBase: .init(numerator: 1, denominator: 1_000),
            language: nil, title: nil, isDefault: true, isForced: false)
        let manifest = NativeMediaRemuxProducer.Manifest(sessionID: UUID(), tracks: [track], sourceDuration: 2,
            requestedSourceTime: 0, decodeAnchorSourceTime: 0, timestampShiftMicroseconds: 0, trackOffsets: [0: 0], trackDecodeStarts: [0: 0])
        return try NativeMediaVODPlan(catalog: catalog, manifest: manifest, initializations: [0: Self.movie()], frameDuration: 1 / 24.0)
    }

    static let sources = ["NativeMediaSeekableAVC", "NativeMediaClosedHEVCClock", "NativeMediaAC3", "NativeMediaEAC3", "NativeMediaMixedDolby", "NativeMediaHighCadenceDolby", "NativeMediaClosedHEVCAC3Clock", "NativeMediaMixedAudioClock"]

    @Test(arguments: sources)
    func actualPublishedMasterDescribesOnlyItsOwnRenditionCodecs(resource: String) async throws {
        let url = try #require(Bundle(for: HLSDescriptionBundle.self).url(forResource: resource, withExtension: "mkv"))
        let server = try NativeMediaRangeFixtureServer(media: Data(contentsOf: url))
        defer { server.stop() }
        let stream = Fixtures.stream(url: try server.start().absoluteString, codec: .h265, fileName: resource + ".mkv").markingTrustedConfiguredServerURL()
        let session = try NativeMediaVODSession(stream: stream)
        defer { session.stop() }
        _ = try await session.start()
        let master = String(decoding: try await session.resource(.master), as: UTF8.self)
        let variants = master.split(separator: "\n").filter { $0.hasPrefix("#EXT-X-STREAM-INF:") }
        let hevc = resource.contains("HEVC") || resource == "NativeMediaMixedAudioClock"
        let video = hevc ? "hvc1.1.6.L93.90" : "avc1.64000a"
        #expect(variants.count == (resource == "NativeMediaMixedDolby" ? 2 : 1))
        for variant in variants {
            let audio = variant.contains("AUDIO-ac3") ? "ac-3" : variant.contains("AUDIO-eac3") ? "ec-3" : "mp4a.40.2"
            #expect(variant.contains("CODECS=\"\(video),\(audio),wvtt\""))
            #expect(variant.contains("RESOLUTION=\(hevc ? "1280x720" : "64x48")"))
            #expect(!variant.contains("FRAME-RATE=") && !variant.contains("VIDEO-RANGE="), "Do not invent maximum cadence or HDR metadata from an average/release label")
        }
        print("NATIVE_HLS_DESCRIPTION source=\(resource) variants=\(variants.joined(separator: " | "))")
        await session.shutdown()
    }

    private static func movie(type: String = "avc1", configuration: Data = Data([1, 100, 0, 10, 255, 225, 0]), extra: Data = Data(), entries: UInt32 = 1) -> Data {
        var visual = Data(repeating: 0, count: 78)
        visual[24] = 5; visual[25] = 0; visual[26] = 2; visual[27] = 208
        let entry = box(type, visual + box(type == "hvc1" ? "hvcC" : "avcC", configuration) + extra)
        var result = box("stsd", integer(0) + integer(entries) + entry)
        for type in ["stbl", "minf", "mdia", "trak", "moov"] { result = box(type, result) }
        return box("ftyp", Data("isom".utf8)) + result
    }

    private static func integer(_ value: UInt32) -> Data { Data((0..<4).map { UInt8((value >> ((3 - $0) * 8)) & 255) }) }
    private static func box(_ type: String, _ payload: Data) -> Data { integer(UInt32(payload.count + 8)) + Data(type.utf8) + payload }
}

private final class HLSDescriptionBundle {}
