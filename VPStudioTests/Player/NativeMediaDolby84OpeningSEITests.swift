import Foundation
import Testing
@testable import VPStudio

@Suite("Native Dolby Vision 8.4 opening-picture metadata", .serialized)
struct NativeMediaDolby84OpeningSEITests {
    private func makeSession(_ suffix: String) throws -> NativeMediaVODSession {
        let fixture = TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/NativeMedia/NativeMediaDolby84\(suffix).mkv")
        let stream = Fixtures.stream(url: fixture.absoluteString, codec: .h265, hdr: .dolbyVision,
            fileName: "Fixture.HEVC.Dolby.Vision.mkv")
        return try NativeMediaVODSession(stream: stream)
    }

    @Test func openingSEIRemainsAuthoritativeWhenStartingAtALaterIDR() async throws {
        let session = try makeSession("OpeningSEI")
        defer { session.stop() }
        let endpoint = try await session.start(preparingSourceTime: 4.25)
        let (master, response) = try await URLSession.shared.data(from: endpoint)
        #expect((response as? HTTPURLResponse)?.statusCode == 200)
        let variant = String(decoding: master, as: UTF8.self)
        #expect(variant.contains("VIDEO-RANGE=HLG") && variant.contains("SUPPLEMENTAL-CODECS=\"dvh1.08.01/db4h\""))

        let playlist = try await session.resource(.playlist(track: 0))
        #expect(String(decoding: playlist, as: UTF8.self).contains("#EXT-X-START:TIME-OFFSET=4.250000"))
        let cue = try await session.resource(.subtitle(track: 2, sequence: 2))
        #expect(String(decoding: cue, as: UTF8.self).contains("DOLBY COLD RESUME"))
        let initialization = try await session.resource(.initialization(track: 0))
        let reader = NativeMediaInitializationReader(data: initialization)
        let entry = try reader.singleSampleEntry()
        let ambient = try reader.unique("amve", in: (entry.payload.lowerBound + 78)..<entry.payload.upperBound)
        #expect(reader.bytes(ambient.payload) == Data([0, 0, 1, 58, 61, 19, 64, 66]))

        var output = initialization
        for sequence in 0..<3 {
            output.append(try await session.resource(.segment(track: 0, sequence: sequence)))
        }
        #expect(session.snapshot.videoEncodingAttempts == 0)
        if let path = ProcessInfo.processInfo.environment["VPSTUDIO_QA_DV84_OPENING_OUTPUT"] {
            try output.write(to: URL(fileURLWithPath: path, isDirectory: true).appendingPathComponent("served.mp4"))
        }
    }

    @Test func aLateFirstDeclarationCannotRetroactivelyDescribeTheMovie() async throws {
        let session = try makeSession("LateSEI")
        defer { session.stop() }
        await #expect(throws: (any Error).self) { _ = try await session.start(preparingSourceTime: 4.25) }
        #expect(session.transportSnapshot == nil && session.snapshot.videoEncodingAttempts == 0)
    }

    @Test func aConflictingResumeSampleCannotPublishWithTheOpeningDescription() async throws {
        let session = try makeSession("ConflictingSEI")
        defer { session.stop() }
        await #expect(throws: (any Error).self) { _ = try await session.start(preparingSourceTime: 4.25) }
        #expect(session.transportSnapshot == nil && session.snapshot.videoEncodingAttempts == 0)
    }
}
