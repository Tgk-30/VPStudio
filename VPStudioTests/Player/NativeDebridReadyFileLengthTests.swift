import Foundation
import Testing
@testable import VPStudio

@Suite("Finished Debrid file length through native preparation", .serialized)
@MainActor
struct NativeDebridReadyFileLengthTests {
    private let bytes = Data([0x1a, 0x45, 0xdf, 0xa3, 0x80]) + Data(repeating: 0x80, count: 40_000)

    @Test(arguments: [DebridServiceType.torBox, .realDebrid])
    func nativeMKVRejectsChangedLengthAfterResolvingThePlayableURL(_ service: DebridServiceType) async throws {
        try await checkMismatch(extension: "mkv", service: service)
    }

    #if !VPSTUDIO_DEBRID_READY_LENGTH_BASELINE
    @Test func progressiveCaptionResumeDoesNotOpenTheDirectItemAfterAProvedMismatch() async throws {
        try await checkMismatch(extension: "mp4", service: .realDebrid)
    }

    @Test func theReadyProofIsNotPersistedOrTransferredToAnEditedStream() throws {
        let ready = try makeReady(extension: "mkv", service: .realDebrid, size: Int64(bytes.count))
        #expect(ready.issuedDebridFileLength == Int64(bytes.count))
        #expect(NativeMediaVODSession.readyNativeRangeLength(ready) == nil, "New proofs do not skip destination resolution")
        #expect(!TorBoxPlaybackPolicy.canBypassNetworkPreflight(ready))

        var name = ready; name.fileName = "Another.mkv"
        var size = ready; size.sizeBytes = 1
        var service = ready; service.debridService = DebridServiceType.torBox.rawValue
        let url = ready.withStreamURL(ready.streamURL.appendingPathComponent("replacement"))
        let headers = ready.withRequestHeaders(["User-Agent": "Other fixture"])
        let restored = try JSONDecoder().decode(StreamInfo.self, from: JSONEncoder().encode(ready))
        for changed in [name, size, service, url, headers, restored, ready.markingTrustedConfiguredServerURL()] {
            #expect(changed.issuedDebridFileLength == nil)
        }
        #expect(!PlayerSourceChoicePolicy.matchesCheckedDestination(ready, current: restored))
    }
    #endif

    private func checkMismatch(extension suffix: String, service: DebridServiceType) async throws {
        // This payload is not a playable video and has no audio, timestamp,
        // or decodable samples. Exercise only the rejection before parsing.
        let origin = try NativeMediaRangeFixtureServer(media: bytes)
        defer { origin.stop() }
        let target = try origin.start()
        let ready = try makeReady(extension: suffix, service: service, size: Int64(bytes.count + 17))
        let resolutions = ResolutionTrace()
        let engine = AVPlayerEngine(resolveStream: { original in
            #expect(original.streamURL == ready.streamURL)
            resolutions.record()
            // Model the ordinary resolver's validated destination change.
            // The fixture is an explicitly trusted loopback origin in this test only.
            return original.withStreamURL(target).markingTrustedConfiguredServerURL()
        })
        let usesBridge = suffix == "mkv"
        #expect(PlayerEngineSelector().supportsNativeBridge(for: ready) == usesBridge)
        await #expect(throws: NativeStreamDeliveryIssue.fileChanged) {
            let prepared = try await engine.prepare(stream: ready, remuxMatroska: usesBridge, sourceTime: 25,
                                                    adaptsProgressiveCaptionResume: !usesBridge)
            await AVPlayerEngine.discardPreparedSession(prepared)
        }
        #expect(resolutions.count == 1)
        let requests = origin.receivedRequests
        let ranges = requests.compactMap { request in
            request.lowercased().components(separatedBy: "\r\n").first { $0.hasPrefix("range:") }
        }
        #expect(requests.count == 1)
        #expect(ranges == ["range: bytes=0-32767"])
        #expect(requests.allSatisfy { !$0.lowercased().contains("\r\nauthorization:") && !$0.lowercased().contains("\r\ncookie:") })
    }

    private func makeReady(extension suffix: String, service: DebridServiceType, size: Int64) throws -> StreamInfo {
        let name = "Series.S01E02.H264.\(suffix)"
        let reference = try #require(DebridReadyTransferReference(service: service, torrentID: "42", hash: String(repeating: "a", count: 40),
                                                                  fileName: name, sizeBytes: size))
        let stream = StreamInfo(streamURL: URL(string: "https://1.1.1.1/opaque")!, quality: .hd1080p, codec: .h264, audio: .unknown,
                                source: .unknown, hdr: .sdr, fileName: name, sizeBytes: size, debridService: service.rawValue)
        #if VPSTUDIO_DEBRID_READY_LENGTH_BASELINE
        return stream.confirmingDebridAVIFile(reference)
        #else
        return stream.confirmingDebridFile(reference)
        #endif
    }
}

private final class ResolutionTrace: @unchecked Sendable {
    private let lock = NSLock()
    private var total = 0
    var count: Int { lock.withLock { total } }
    func record() { lock.withLock { total += 1 } }
}
