import Foundation
import Testing
@testable import VPStudio

@Suite("Native HDR10+ HEVC packet copy", .serialized)
struct NativeHDR10PlusPacketCopyTests {
    @Test func appleModeInspectsHDR10PlusMatroskaBeforeChoosingADecoder() {
        let selector = PlayerEngineSelector()
        for codec in [VideoCodec.h265, .unknown] {
            let stream = Fixtures.stream(url: "https://cdn.example.com/f/utm12", codec: codec,
                                         hdr: .hdr10Plus, fileName: "Movie.HEVC.HDR10Plus.mkv")
            #expect(selector.supportsNativeBridge(for: stream))
            #expect(selector.engineOrder(for: stream, playbackMode: .apple) == [.avPlayer])
            #expect(selector.engineOrder(for: stream, playbackMode: .ksPlayerDirect) == [.ksPlayer])
        }
        let unsupported: [(VideoCodec, String)] = [(.h265, "Movie.HEVC.webm"), (.av1, "Movie.AV1.mkv")]
        for (codec, name) in unsupported {
            let stream = Fixtures.stream(codec: codec, hdr: .hdr10Plus, fileName: name)
            #expect(!selector.supportsNativeBridge(for: stream))
        }
    }

    #if !VPSTUDIO_HDR10PLUS_BASELINE
    @Test func unlabeledMatroskaAuthorsNativeHLSAndPreservesAllSceneMetadata() async throws {
        try await Task.detached {
            let output = try Self.produce("NativeHDR10PlusHEVC")
            let plan = output.plan
            let description = try NativeMediaHLSVideoDescription(initialization: output.initialization)
            #expect(plan.manifest.tracks.count == 1)
            #expect(plan.manifest.tracks.first?.hasHDR10Plus == true)
            #expect(description.codec.hasPrefix("hvc1.2."))
            #expect(description.videoRange == "PQ")
            #expect(!plan.allowsVideoConversion)
            let master = String(decoding: try #require(plan.playlists[.master]), as: UTF8.self)
            #expect(master.hasPrefix("#EXTM3U\n#EXT-X-VERSION:10\n"))
            #expect(master.contains("CODECS=\"\(description.codec)\""))
            #expect(master.contains("SUPPLEMENTAL-CODECS=\"\(description.codec)/cdm4\""))
            #expect(master.contains("VIDEO-RANGE=PQ"))
            #expect(output.fragments.count == 3)
            for (sequence, fragment) in output.fragments.enumerated() {
                #expect(fragment.timing.sampleCount == 48)
                #expect(fragment.videoAccessPoint == .idr)
                for (index, signal) in Self.signals.enumerated() {
                    #expect((fragment.bytes.range(of: signal) != nil) == (index == sequence))
                }
                try Self.archive(fragment.bytes, named: "segment-\(sequence).m4s")
            }
            try Self.archive(output.initialization, named: "init.mp4")
            try Self.archive(Data(master.utf8), named: "master.m3u8")
        }.value
    }

    @Test func coldMiddleSegmentKeepsItsOwnMetadataAndClock() async throws {
        try await Task.detached {
            let output = try Self.produce("NativeHDR10PlusHEVC", requiresHDR10Plus: true, sequence: 1)
            #expect(output.plan.manifest.tracks.first?.hasHDR10Plus == true)
            let fragment = try #require(output.fragments.first)
            #expect(output.fragments.count == 1)
            #expect(fragment.timing.sequenceNumber == 2)
            #expect(fragment.timing.sampleCount == 48)
            #expect(fragment.timing.decodeTime > 0)
            #expect(fragment.bytes.range(of: Self.signals[1]) != nil)
            #expect(fragment.bytes.range(of: Self.signals[0]) == nil)
            try Self.archive(fragment.bytes, named: "cold-segment-1.m4s")
        }.value
    }

    @Test func mislabeledPQIsRejectedInsteadOfAdvertisingHDR10Plus() async throws {
        try await Task.detached {
            #expect(throws: NativeMediaRemuxProducer.Failure.unsupportedTracks) {
                _ = try Self.produce("NativeHDR10PlusNameOnly", requiresHDR10Plus: true)
            }
            let output = try Self.produce("NativeHDR10PlusNameOnly")
            let master = String(decoding: try #require(output.plan.playlists[.master]), as: UTF8.self)
            #expect(output.plan.manifest.tracks.first?.hasHDR10Plus == false)
            #expect(master.contains("#EXT-X-VERSION:7"))
            #expect(master.contains("VIDEO-RANGE=PQ"))
            #expect(!master.contains("cdm4"))
        }.value
    }

    @Test func missingMetadataAtAColdFragmentIsNotPublishedAsHDR10Plus() async throws {
        try await Task.detached {
            #expect(throws: NativeMediaRemuxProducer.Failure.muxer(.invalidPacket)) {
                _ = try Self.produce("NativeHDR10PlusMissingLater", requiresHDR10Plus: true, sequence: 1)
            }
        }.value
    }

    // Whole registered T.35 payloads generated independently of the Swift
    // parser. Distinct scenes make copying the opening signal detectable.
    private static let signals: [Data] = [
        Data([0xb5, 0, 0x3c, 0, 1, 4, 1, 0x40, 0, 0x1f, 0x40, 0x5d, 0xc0, 0x32, 0xc8, 0x1b,
              0x58, 0x04, 0xe2, 0x09, 0x90, 0x3e, 0x83, 0x18, 0x9c, 0x40, 0x0a, 0]),
        Data([0xb5, 0, 0x3c, 0, 1, 4, 1, 0x40, 0, 0x1f, 0x40, 0x65, 0x90, 0x36, 0xb0, 0x1d,
              0x4c, 0x05, 0xdc, 0x09, 0x90, 0x4e, 0x23, 0x18, 0xab, 0xe0, 0x0a, 0]),
        Data([0xb5, 0, 0x3c, 0, 1, 4, 1, 0x40, 0, 0x1f, 0x40, 0x6d, 0x60, 0x3a, 0x98, 0x1f,
              0x40, 0x06, 0xd6, 0x09, 0x90, 0x5d, 0xc3, 0x18, 0xbb, 0x80, 0x0a, 0])
    ]

    private static func produce(_ fixture: String, requiresHDR10Plus: Bool = false, sequence: Int? = nil) throws
        -> (plan: NativeMediaVODPlan, initialization: Data, fragments: [NativeMediaRemuxProducer.Fragment]) {
        let url: URL
        if let worktree = ProcessInfo.processInfo.environment["VPSTUDIO_WORKTREE"] {
            url = URL(fileURLWithPath: worktree)
                .appendingPathComponent("VPStudioTests/Fixtures/NativeMedia/\(fixture).mkv")
        } else {
            url = try #require(Bundle(for: HDR10PlusFixtureMarker.self).url(forResource: fixture, withExtension: "mkv"))
        }
        let reader = try NativeMediaFileReader(url: url)
        let catalog = try NativeMatroskaCueCatalog.read(from: reader)
        try #require(catalog.tracks.map(\.codecID) == ["V_MPEGH/ISO/HEVC"])
        let boundaries: [TimeInterval] = [0, 2, 4, 6]
        let input = try NativeMediaInput.openingVOD(reader: reader, container: .matroska, matroska: catalog)
        let producer = try NativeMediaRemuxProducer(input: input, seekingToSourceTime: boundaries[sequence ?? 0],
            fragmentBoundaries: boundaries, endingAtSourceTime: sequence.map { boundaries[$0 + 1] },
            initialFragmentIndex: Int32((sequence ?? 0) + 1), matroskaTimedTrackCount: 1,
            matroskaCueCatalog: catalog, requiresHDR10Plus: requiresHDR10Plus)
        var manifest: NativeMediaRemuxProducer.Manifest?, initializations: [Int32: Data] = [:]
        var fragments: [NativeMediaRemuxProducer.Fragment] = []
        try producer.run { event in
            switch event {
            case .manifest(let value): manifest = value
            case .initialization(let value): initializations[value.trackIndex] = value.bytes
            case .fragment(let value): fragments.append(value)
            case .subtitle, .completed: break
            }
        }
        let measured = try #require(manifest)
        let plan: NativeMediaVODPlan
        if sequence != nil {
            // Cold generations are checked against the opening plan, not
            // published as a new timeline rooted at the seek point.
            plan = try produce(fixture, requiresHDR10Plus: requiresHDR10Plus).plan
            #expect(measured.tracks == plan.manifest.tracks)
        } else {
            plan = try NativeMediaVODPlan(catalog: catalog, manifest: measured,
                initializations: initializations, frameDuration: 1 / 24, allowsVideoConversion: true)
        }
        #expect(plan.boundaries == boundaries)
        for (offset, fragment) in fragments.enumerated() {
            // Whole-file producer sequences advance; the VOD publisher
            // generates and checks one independently numbered interval.
            if let sequence { try plan.validate(fragment, sequence: sequence) }
            else { #expect(fragment.timing.sequenceNumber == UInt32(offset + 1)) }
        }
        return (plan, try #require(initializations[plan.videoIndex]), fragments)
    }

    private static func archive(_ data: Data, named name: String) throws {
        guard let output = ProcessInfo.processInfo.environment["VPSTUDIO_HDR10PLUS_OUTPUT"] else { return }
        try data.write(to: URL(fileURLWithPath: output).appendingPathComponent(name))
    }
    #endif
}

private final class HDR10PlusFixtureMarker: NSObject {}
