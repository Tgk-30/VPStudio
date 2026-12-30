import Foundation
import Testing
@testable import VPStudio

@Suite("Indexed native Dolby Vision 8.4", .serialized)
struct NativeMediaDolby84Tests {
    private func stream(_ fixture: String) -> StreamInfo {
        let url = TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/NativeMedia/\(fixture).mkv")
        return Fixtures.stream(url: url.absoluteString, codec: .h265, hdr: .dolbyVision,
            fileName: "Fixture.HEVC.Dolby.Vision.mkv")
    }

    @Test func hlgDolbyVisionPublishesTheAuthoredAmbientEnvironmentAndResumedCue() async throws {
        let session = try NativeMediaVODSession(stream: stream("NativeMediaDolby84"))
        defer { session.stop() }
        let endpoint = try await session.start(preparingSourceTime: 4.25)
        let master = String(decoding: try await session.resource(.master), as: UTF8.self)
        #expect(master.contains("SUPPLEMENTAL-CODECS=\"dvh1.08.01/db4h\""))
        #expect(master.contains("VIDEO-RANGE=HLG") && !master.contains("VIDEO-RANGE=PQ"))
        #expect(master.contains("CODECS=\"hvc1.2.") && master.contains("FRAME-RATE=24.000"))
        let initialization = try await session.resource(.initialization(track: 0))
        let reader = NativeMediaInitializationReader(data: initialization)
        let entry = try reader.singleSampleEntry()
        let children = (entry.payload.lowerBound + 78)..<entry.payload.upperBound
        let ambient = try reader.unique("amve", in: children)
        #expect(reader.bytes(ambient.payload) == Data([0, 0, 1, 58, 61, 19, 64, 66]))
        _ = try reader.unique("dvvC", in: children)

        let manifest = try await session.resource(.playlist(track: 0))
        #expect(String(decoding: manifest, as: UTF8.self).contains("#EXT-X-START:TIME-OFFSET=4.250000"))
        let cue = try await session.resource(.subtitle(track: 2, sequence: 2))
        #expect(String(decoding: cue, as: UTF8.self).contains("DOLBY COLD RESUME"))
        var output = initialization
        for sequence in 0..<3 {
            output.append(try await session.resource(.segment(track: 0, sequence: sequence)))
        }
        #expect(session.snapshot.videoEncodingAttempts == 0)
        let (bytes, response) = try await URLSession.shared.data(from: endpoint)
        #expect((response as? HTTPURLResponse)?.statusCode == 200)
        #expect(String(decoding: bytes, as: UTF8.self) == master)

        if let path = ProcessInfo.processInfo.environment["VPSTUDIO_QA_DV84_OUTPUT"] {
            let directory = URL(fileURLWithPath: path, isDirectory: true)
            try output.write(to: directory.appendingPathComponent("served.mp4"))
            try master.write(to: directory.appendingPathComponent("master.m3u8"), atomically: true, encoding: .utf8)
        }
        for byte in [ambient.extent.lowerBound + 4, ambient.payload.lowerBound + 3] {
            var invalid = initialization
            invalid[byte] ^= 1
            #expect(throws: (any Error).self) { try NativeMediaHLSVideoDescription(initialization: invalid) }
        }
    }

    @Test func hlgDolbyVisionWithoutAuthoredAmbientEnvironmentPublishesNoEndpoint() async throws {
        let session = try NativeMediaVODSession(stream: stream("NativeMediaDolby84MissingAmbient"))
        defer { session.stop() }
        await #expect(throws: (any Error).self) { _ = try await session.start(preparingSourceTime: 4.25) }
        #expect(session.transportSnapshot == nil && session.snapshot.videoEncodingAttempts == 0)
    }
}
