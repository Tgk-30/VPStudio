import Foundation
import CryptoKit
import Libavcodec
import Libavformat
import Libavutil
import Testing
@testable import VPStudio

@Suite("Native custom-AVIO input")
struct NativeMediaInputTests {
    @Test(arguments: NativeMediaInput.Container.allCases) @MainActor
    func refusesBlockingDemuxOnTheMainThread(_ container: NativeMediaInput.Container) {
        let reader = InvalidNativeInputReader()
        #expect(throws: NativeMediaInput.Failure.invalidExecutor) { try NativeMediaInput(reader: reader, container: container) }
        #expect(reader.readCount == 0)
    }

    @Test(arguments: NativeMediaInput.Container.allCases)
    func malformedInputFailsAndClosesItsReader(_ container: NativeMediaInput.Container) async throws {
        let reader = InvalidNativeInputReader()
        try await worker {
            do {
                _ = try NativeMediaInput(reader: reader, container: container)
                Issue.record("Malformed input unexpectedly opened")
            } catch NativeMediaInput.Failure.ffmpeg(let code) {
                #expect(code < 0)
            }
        }
        #expect(reader.readCount > 0 && reader.readCount < 100)
        #expect(reader.cancelCount == 1)
    }

    @Test(arguments: NativeMediaInput.Container.allCases)
    func readerErrorIsNotMistakenForCleanEOFAndIsRedacted(_ container: NativeMediaInput.Container) async throws {
        let reader = InvalidNativeInputReader(error: .blockedDestination)
        try await worker {
            #expect(throws: NativeMediaInput.Failure.input) { try NativeMediaInput(reader: reader, container: container) }
        }
        #expect(reader.cancelCount == 1)
    }

    @Test(arguments: NativeMediaInput.Container.allCases)
    func decoderOpenRetainsTheSafeDeliveryReasonWithoutPublishingAnInput(_ container: NativeMediaInput.Container) async throws {
        let reader = InvalidNativeInputReader(error: .missingValidator)
        try await worker {
            #expect(throws: NativeMediaInput.Failure.streamDelivery(.unverifiedFile)) {
                try NativeMediaInput(reader: reader, container: container)
            }
        }
        #expect(reader.readCount > 0 && reader.cancelCount == 1)
    }

    @Test(arguments: NativeMediaInput.Container.allCases)
    func cancellationDuringOpenRetainsCancellationInsteadOfDemuxFailure(_ container: NativeMediaInput.Container) async throws {
        let reader = InvalidNativeInputReader(error: .cancelled)
        try await worker {
            #expect(throws: NativeMediaInput.Failure.cancelled) { try NativeMediaInput(reader: reader, container: container) }
        }
        #expect(reader.cancelCount == 1)
    }

    @Test(arguments: [NativeMediaInput.Container.matroska, .isoBaseMedia])
    func realHTTPRangesDemuxEveryAuthoredTrackAndSeekWithoutChangingCodedPackets(_ container: NativeMediaInput.Container) async throws {
        try await worker {
            let bundle = Bundle(for: NativeInputBundleMarker.self)
            let isMatroska = container == .matroska
            let source = try Data(contentsOf: #require(bundle.url(forResource: "NativeMediaRange", withExtension: isMatroska ? "mkv" : "mp4")))
            let expected = try JSONDecoder().decode([NativeInputPacketRecord].self, from: Data(contentsOf:
                #require(bundle.url(forResource: isMatroska ? "NativeMediaRangePackets" : "NativeMediaRangeMP4Packets", withExtension: "json"))))
            let server = try NativeMediaRangeFixtureServer(media: source)
            defer { server.stop() }
            let url = try server.start()
            let stream = Fixtures.stream(url: url.absoluteString, fileName: isMatroska ? "fixture.HEVC.mkv" : "fixture.HEVC.mp4").markingTrustedConfiguredServerURL()
            let reader = try NativeMediaHTTPRangeReader(stream: stream, chunkBytes: 1_024)
            let input = try NativeMediaInput(reader: reader, container: container)
            try input.withContext { context in
                #expect(context.pointee.nb_streams == 5)
                let types = (0..<5).map { context.pointee.streams[$0]!.pointee.codecpar.pointee.codec_type }
                #expect(types == [AVMEDIA_TYPE_VIDEO, AVMEDIA_TYPE_AUDIO, AVMEDIA_TYPE_AUDIO, AVMEDIA_TYPE_SUBTITLE, AVMEDIA_TYPE_SUBTITLE])
                var packet = av_packet_alloc()
                defer { av_packet_free(&packet) }
                let allocated = try #require(packet)
                var actual: [NativeInputPacketRecord] = []
                while actual.count <= 512 {
                    let result = av_read_frame(context, allocated)
                    if result == -541_478_725 { break }
                    try #require(result >= 0)
                    actual.append(try NativeInputPacketRecord(packet: allocated))
                    av_packet_unref(allocated)
                }
                #expect(actual == expected)
                let beforeSeek = server.receivedRequests.count
                let videoBase = context.pointee.streams[0]!.pointee.time_base
                let target = av_rescale_q(1_500, AVRational(num: 1, den: 1_000), videoBase)
                let earliest = av_rescale_q(1_000, AVRational(num: 1, den: 1_000), videoBase)
                let sought = avformat_seek_file(context, 0, Int64.min, target, target, AVSEEK_FLAG_BACKWARD)
                try #require(sought >= 0)
                var foundVideo = false
                for _ in 0..<100 {
                    try #require(av_read_frame(context, allocated) >= 0)
                    let record = try NativeInputPacketRecord(packet: allocated)
                    av_packet_unref(allocated)
                    #expect(expected.contains(record))
                    if record.streamIndex == 0 {
                        #expect(record.presentation.map { $0 >= earliest && $0 <= target } == true)
                        foundVideo = true
                        break
                    }
                }
                #expect(foundVideo)
                #expect(server.receivedRequests.count > beforeSeek)
                #expect(server.connectionCount == 1)
                #expect(server.receivedRequests.allSatisfy { $0.contains("Accept-Encoding: identity") })
            }
            input.cancel()
            #expect(throws: NativeMediaInput.Failure.cancelled) { try input.withContext { _ in } }
        }
    }

    @Test func realHTTPRedirectIsRejectedWithoutFollowingTheLocation() async throws {
        try await worker {
            let server = try NativeMediaRangeFixtureServer(media: Data([0]), redirects: true)
            defer { server.stop() }
            let url = try server.start()
            let reader = try NativeMediaHTTPRangeReader(stream:
                Fixtures.stream(url: url.absoluteString, fileName: "fixture.mkv").markingTrustedConfiguredServerURL())
            var bytes = [UInt8](repeating: 0, count: 1)
            #expect(throws: NativeMediaHTTPRangeReader.Failure.redirected) {
                try bytes.withUnsafeMutableBufferPointer { try reader.read(into: $0.baseAddress!, count: 1) }
            }
            #expect(server.receivedRequests.count == 1)
        }
    }

    @Test func defaultContainerDoesNotSilentlySniffMP4() async throws {
        try await worker {
            let url = try #require(Bundle(for: NativeInputBundleMarker.self).url(forResource: "NativeMediaRange", withExtension: "mp4"))
            let reader = try NativeMediaFileReader(url: url)
            do {
                _ = try NativeMediaInput(reader: reader)
                Issue.record("The Matroska default unexpectedly accepted MP4")
            } catch NativeMediaInput.Failure.ffmpeg(let code) {
                #expect(code < 0)
            }
        }
    }

    @Test func isoInputDisablesExternalReferencesAndIndependentTrackSeeks() async throws {
        try await worker {
            let url = try #require(Bundle(for: NativeInputBundleMarker.self).url(forResource: "NativeMediaRange", withExtension: "mp4"))
            let input = try NativeMediaInput(reader: NativeMediaFileReader(url: url), container: .isoBaseMedia)
            try input.withContext { context in
                for name in ["enable_drefs", "use_absolute_path", "seek_streams_individually"] {
                    var value: Int64 = -1
                    let result = av_opt_get_int(context.pointee.priv_data, name, 0, &value)
                    #expect(result == 0)
                    #expect(value == 0)
                }
            }
        }
    }

    private func worker(_ operation: @escaping @Sendable () throws -> Void) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            DispatchQueue.global(qos: .userInitiated).async { continuation.resume(with: Result(catching: operation)) }
        }
    }
}

private final class NativeInputBundleMarker: NSObject {}

private struct NativeInputPacketRecord: Codable, Equatable {
    let streamIndex: Int32
    let presentation: Int64?
    let payloadSHA256: String

    init(packet: UnsafePointer<AVPacket>) throws {
        let value = packet.pointee
        let data = try #require(value.data)
        streamIndex = value.stream_index
        presentation = value.pts == Int64.min ? nil : value.pts
        payloadSHA256 = SHA256.hash(data: Data(bytes: data, count: Int(value.size))).map { String(format: "%02x", $0) }.joined()
    }
}

private final class InvalidNativeInputReader: NativeMediaByteReader, @unchecked Sendable {
    private let error: NativeMediaHTTPRangeReader.Failure?
    private let lock = NSLock()
    private var reads = 0
    private var cancellations = 0
    init(error: NativeMediaHTTPRangeReader.Failure? = nil) { self.error = error }
    var readCount: Int { lock.withLock { reads } }
    var cancelCount: Int { lock.withLock { cancellations } }
    func read(into buffer: UnsafeMutablePointer<UInt8>, count: Int) throws -> Int {
        lock.withLock { reads += 1 }
        if let error { throw error }
        return 0
    }
    func seek(to offset: Int64, relativeTo origin: Int32) throws -> Int64 { 0 }
    func size() throws -> Int64 { 0 }
    func cancel() { lock.withLock { cancellations += 1 } }
}
