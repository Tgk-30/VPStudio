import Foundation
import Testing
@testable import VPStudio

@Suite("Demand-driven native cold startup", .serialized)
struct NativeMediaColdStartTests {
    @Test func adaptiveReadAheadStartsSmallAndNeverAlignsAResumeBackwards() async throws {
        try await Task.detached {
            let server = try NativeMediaRangeFixtureServer(media: Data((0..<512).map { UInt8($0 % 256) }))
            defer { server.stop() }
            let stream = Fixtures.stream(url: try server.start().absoluteString, fileName: "movie.mp4").markingTrustedConfiguredServerURL()
            let reader = try NativeMediaHTTPRangeReader(stream: stream, chunkBytes: 64, initialReadAheadBytes: 16,
                                                       representationPin: .init())
            defer { reader.cancel() }
            #expect(try read(reader) == 0)
            #expect(server.receivedRequests.count == 1)
            #expect(server.receivedRequests[0].lowercased().contains("range: bytes=0-0\r\n"))
            _ = try reader.seek(to: 100, relativeTo: SEEK_SET)
            try reader.setReadAhead(bytes: 64)
            #expect(try read(reader) == 100)
            // Aligning to the old 64-byte block would pull [64,100) even though
            // the requested scene begins at100. Those bytes can be unavailable.
            #expect(server.receivedRequests[1].lowercased().contains("range: bytes=100-163\r\n"))
            #expect(server.receivedRequests[1].lowercased().contains("if-range: \"native-range-fixture\"\r\n"))
            try reader.setReadAhead(bytes: 16)
            _ = try reader.seek(to: 200, relativeTo: SEEK_SET)
            #expect(try read(reader) == 200)
            #expect(server.receivedRequests[2].lowercased().contains("range: bytes=200-215\r\n"))
            for bytes in [0, 65] {
                #expect(throws: NativeMediaHTTPRangeReader.Failure.invalidSeek) { try reader.setReadAhead(bytes: bytes) }
            }
            #expect(try read(reader) == 201)
        }.value
    }

    @Test func invalidInitialReadAheadCannotStartANetworkRequest() throws {
        let stream = Fixtures.stream(url: "http://127.0.0.1:45678/media", fileName: "movie.mp4").markingTrustedConfiguredServerURL()
        for size in [0, 65] {
            #expect(throws: NativeMediaHTTPRangeReader.Failure.invalidSource) {
                try NativeMediaHTTPRangeReader(stream: stream, chunkBytes: 64, initialReadAheadBytes: size)
            }
        }
    }

    @Test func nativeHDRBackpressureReservesTheCurrentPictureWithinItsRawBudget() throws {
        for (width, height, expected) in [(3_840, 2_160, 9), (4_096, 2_160, 9), (1_920, 1_080, 42), (1_280, 720, 96)] {
            let count = try NativeVideoRendition.maximumPendingHDRPictures(width: width, height: height)
            let stride = ((width * 2 + 31) / 32) * 32, pictureBytes = stride * height * 3 / 2
            #expect(count == expected)
            #expect((count + 1) * pictureBytes <= 256 * 1_024 * 1_024)
        }
        for (width, height) in [(0, 2_160), (8_192, 2_160), (3_841, 2_160)] {
            #expect(throws: NativeVideoRendition.Failure.unsupported) {
                try NativeVideoRendition.maximumPendingHDRPictures(width: width, height: height)
            }
        }
    }

    @Test @MainActor func readAheadControlCannotStartBlockingIOOnTheMainThread() throws {
        let stream = Fixtures.stream(url: "http://127.0.0.1:45678/media", fileName: "movie.mp4").markingTrustedConfiguredServerURL()
        let reader = try NativeMediaHTTPRangeReader(stream: stream, chunkBytes: 64, initialReadAheadBytes: 16)
        defer { reader.cancel() }
        #expect(throws: NativeMediaHTTPRangeReader.Failure.invalidExecutor) { try reader.setReadAhead(bytes: 64) }
    }

    @Test func aConvertedColdResumeEncodesOnlyItsActualEntryAndReusesIt() async throws {
        let url = try #require(Bundle(for: ColdStartBundleMarker.self).url(forResource: "NativeMediaRange", withExtension: "mp4"))
        let stream = Fixtures.stream(url: url.absoluteString, fileName: "NativeMediaRange.mp4")
        let session = try NativeMediaVODSession(stream: stream, copiesOpenGOPs: false)
        do {
            _ = try await session.start(preparingSourceTime: 1.25)
            #expect(session.snapshot.videoEncodingAttempts == 1)
            let resumed = try await session.resource(.segment(track: 0, sequence: 1))
            #expect(try NativeFragmentTiming(fragment: resumed).sampleCount == 24)
            #expect(session.snapshot.videoEncodingAttempts == 1)
            let master = String(decoding: try await session.resource(.master), as: UTF8.self)
            #expect(master.contains("#EXT-X-START:TIME-OFFSET=1.250000,PRECISE=YES"))
            _ = try await session.resource(.segment(track: 0, sequence: 0))
            #expect(session.snapshot.videoEncodingAttempts == 2)
            #expect(try await session.resource(.segment(track: 0, sequence: 1)) == resumed)
            #expect(session.snapshot.videoEncodingAttempts == 2)
            await session.shutdown()
            #expect(session.snapshot.activeJobs == 0 && session.snapshot.stopped)
        } catch { await session.shutdown(); throw error }
    }

    @Test func aGenerationHonoursAnExplicitlySmallerReaderCeiling() async throws {
        let url = try #require(Bundle(for: ColdStartBundleMarker.self).url(forResource: "NativeMediaRange", withExtension: "mp4"))
        let fixture = try await Task.detached {
            let server = try NativeMediaRangeFixtureServer(media: Data(contentsOf: url))
            return (server, try server.start())
        }.value
        defer { fixture.0.stop() }
        let stream = Fixtures.stream(url: fixture.1.absoluteString, fileName: "movie.mp4").markingTrustedConfiguredServerURL()
        let session = try NativeMediaVODSession(container: .isoBaseMedia, copiesOpenGOPs: false) { pin in
            try NativeMediaHTTPRangeReader(stream: stream, chunkBytes: 4_096, representationPin: pin)
        }
        do {
            _ = try await session.start(preparingSourceTime: 1.25)
            #expect(try await session.resource(.segment(track: 0, sequence: 1)).count > 0)
            #expect(session.snapshot.videoEncodingAttempts == 1)
            #expect(!fixture.0.receivedRequests.isEmpty)
            for request in fixture.0.receivedRequests {
                let line = try #require(request.components(separatedBy: "\r\n").first { $0.lowercased().hasPrefix("range: bytes=") })
                let values = line.split(separator: "=").last!.split(separator: "-").compactMap { Int($0) }
                #expect(values.count == 2 && values[1] - values[0] + 1 <= 4_096)
            }
            await session.shutdown()
        } catch { await session.shutdown(); throw error }
    }
}

private func read(_ reader: NativeMediaHTTPRangeReader) throws -> UInt8 {
    var value: UInt8 = 0
    try #require(reader.read(into: &value, count: 1) == 1)
    return value
}
private final class ColdStartBundleMarker: NSObject {}
