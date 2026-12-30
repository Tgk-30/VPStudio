import AVFoundation
import Foundation
import Testing
@testable import VPStudio

@Suite("Indexed native Dolby Vision 8.1", .serialized)
struct NativeMediaDolby81Tests {
    @Test func hdr10CompatibleDolbyVisionPreparesTheRequestedIntervalWithoutEncoding() async throws {
        let fixture = TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/NativeMedia/NativeMediaDolby81.mkv")
        let stream = Fixtures.stream(url: fixture.absoluteString, codec: .h265, hdr: .dolbyVision,
            fileName: "Fixture.HEVC.Dolby.Vision.mkv")
        #expect(NativeMediaVODSession.canAttempt(stream))
        #expect(PlayerEngineSelector().engineOrder(for: stream, playbackMode: .apple) == [.avPlayer])
        let session = try NativeMediaVODSession(stream: stream)
        defer { session.stop() }
        let endpoint = try await session.start(preparingSourceTime: 4.25)
        let master = String(decoding: try await session.resource(.master), as: UTF8.self)
        #expect(master.contains("SUPPLEMENTAL-CODECS=\"dvh1.08.01/db1p\"") && master.contains("VIDEO-RANGE=PQ"))
        #expect(master.contains("CODECS=\"hvc1.2.") && master.contains("FRAME-RATE=24.000"))
        let initialization = try await session.resource(.initialization(track: 0))
        #expect(initialization.range(of: Data("dvvC".utf8)) != nil)
        #expect(session.snapshot.videoEncodingAttempts == 0)
        let caption = try await session.resource(.subtitle(track: 2, sequence: 2))
        #expect(String(decoding: caption, as: UTF8.self).contains("DOLBY COLD RESUME"))
        let manifest = try await session.resource(.playlist(track: 0))
        #expect(String(decoding: manifest, as: UTF8.self).contains("#EXT-X-START:TIME-OFFSET=4.250000"))

        var output = initialization
        for sequence in 0..<3 {
            output.append(try await session.resource(.segment(track: 0, sequence: sequence)))
        }
        if let directory = ProcessInfo.processInfo.environment["VPSTUDIO_QA_DV81_OUTPUT"] {
            let directory = URL(fileURLWithPath: directory, isDirectory: true)
            try output.write(to: directory.appendingPathComponent("served.mp4"))
            try master.write(to: directory.appendingPathComponent("master.m3u8"), atomically: true, encoding: .utf8)
        }
        let (bytes, response) = try await URLSession.shared.data(from: endpoint)
        #expect((response as? HTTPURLResponse)?.statusCode == 200)
        #expect(String(decoding: bytes, as: UTF8.self) == master)
    }

    @Test func dolbyVisionClaimWithoutAnActualConfigurationDoesNotPublish() async throws {
        let fixture = TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/NativeMedia/NativeMediaClosedHEVCClock.mkv")
        let stream = Fixtures.stream(url: fixture.absoluteString, codec: .h265, hdr: .dolbyVision,
            fileName: "Fixture.Dolby.Vision.mkv")
        let session = try NativeMediaVODSession(stream: stream)
        defer { session.stop() }
        await #expect(throws: NativeMediaVODSession.Failure.unsupported) {
            _ = try await session.start(preparingSourceTime: 4.25)
        }
        #expect(session.transportSnapshot == nil && session.snapshot.videoEncodingAttempts == 0)
    }

    @Test func supplementalCodecRefusesAnEnhancementLayerOrIncompatibleProfile() throws {
        let record = Data([1, 0, 0x10, 0x0d, 0x10] + Array(repeating: 0, count: 19))
        #expect(try NativeDolbyVisionProfile8(boxPayload: record).supplementalCodec == "dvh1.08.01/db1p")
        for (offset, value): (Int, UInt8) in [(2, 0x0a), (3, 0x0f), (3, 0x09), (4, 0x20), (5, 1)] {
            var invalid = record
            invalid[offset] = value
            #expect(throws: NativeDolbyVisionProfile8.Failure.self) { try NativeDolbyVisionProfile8(boxPayload: invalid) }
        }
    }
}
